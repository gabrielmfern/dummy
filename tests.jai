#import "Basic";
#import "Process";
#import "String";
#import "Thread";
#import "Socket";
#import,file "./dummy.jai";

BUILD_FLAGS :: "-output_path .build";

#add_context suite_depth: s64;
describe :: (name: string, body: Code) #expand {
    for 1..context.suite_depth print("    ");
    print("%:\n", name);
    context.suite_depth += 1;
    defer context.suite_depth -= 1;

    #insert body;
}
test :: (name: string, body: Code) #expand {
    for 1..context.suite_depth print("    ");
    print("% ", name);
    for 1..max(3, 100 - 4 * context.suite_depth - name.count) print(".");

    #insert body;

    // If the body of the test ran and got here, it means the asserts succeed.
    // If it had failed, the program would've exited.
    print(" \e[32mOK\e[0m\n");
    print_test_logs();
}

test_logs: [..] string;
test_logs_mutex: Mutex;
print_test_logs :: () {
    lock(*test_logs_mutex);
    defer unlock(*test_logs_mutex);
    for test_logs {
        for line: split(trim_right(it), "\n",, temp) {
            for 0..context.suite_depth print("    ");
            print("%\n", line);
        }
        free(it);
    }
    array_reset_keeping_memory(*test_logs);
}
server_proc :: (thread: *Thread) -> s64 {
    request: Message;
    while true {
        client := accept((cast(*Socket) thread.data).*);
        while next_request(client, *request) {
            response := create_response(.OK, close = !request.keep_alive);
            append(*response.body, "hey, dude!!! this was sent over the worst protocol ever!!");
            assert(send_message_builder(client, *response), "Could not send response.");
        }
    }
    return 0;
}

connect_to_server :: () -> Socket {
    s := socket(AF_INET, .STREAM, .TCP);
    address: sockaddr_in;
    address.sin_family           = AF_INET;
    address.sin_addr.S_un.S_addr = htonl(0x7f000001);
    address.sin_port             = htons(3000);
    assert(connect(s, cast(*sockaddr) *address, size_of(sockaddr_in)) == 0, "Could not connect to the server: %", get_last_socket_error());
    timeout_ms: u32 = 1000;
    setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, cast(*u8) *timeout_ms, size_of(u32));
    return s;
}

main :: () {
    assert(socket_init(), "Could not init socket.");

    describe("dummy server", #code {
        server := socket(AF_INET, .STREAM, .TCP);
        bind(server, "127.0.0.1", 3000);
        listen(server, SOMAXCONN);

        log("Server is running on port 3000.\n");

        init(*test_logs_mutex);
        context.logger = (message: string, data: *void, info: Log_Info) {
            lock(*test_logs_mutex);
            defer unlock(*test_logs_mutex);
            array_add(*test_logs, copy_string(message));
        };

        server_thread: Thread;
        assert(thread_init(*server_thread, server_proc), "Could not start thread with the server.");
        server_thread.data = *server;
        thread_start(*server_thread);
        defer thread_deinit(*server_thread);

        context.assertion_failed = (loc: Source_Code_Location, message: string) -> bool {
            print(" \e[31mFAILED\e[0m\n");
            print_test_logs();
            for 0..context.suite_depth print("    ");
            print("%:%: %\n", loc.fully_pathed_filename, loc.line_number, message);
            exit(1);
            return true;
        };

        test("properly responds to an httpie request", #code {
            result, output := run_command("http", "--ignore-stdin", "-v", "GET", "http://localhost:3000",
                capture_and_return_output = true);
            log("%", output);
            assert(result.exit_code == 0, "httpie request succeeded");
            BEFORE_DATE :: "GET / HTTP/1.1\r\nAccept-Encoding: gzip, deflate, zstd\r\nAccept: */*\r\nConnection: keep-alive\r\nUser-Agent: HTTPie/3.2.2\r\nHost: localhost:3000\r\n\r\n\n\nHTTP/1.1 200 OK\r\nDate: ";
            DATE        :: "Sun, 06 Nov 1994 08:49:37";
            AFTER_DATE  :: " GMT\r\nContent-Length: 57\r\n\r\nhey, dude!!! this was sent over the worst protocol ever!!";
            assert(   output.count == BEFORE_DATE.count + DATE.count + AFTER_DATE.count
                   && begins_with(output, BEFORE_DATE)
                   && ends_with(output, AFTER_DATE));
        });

        request: Message_Builder;
        response: Message;
        defer free(*response);

        test("only supports HTTP/1.1", #code {
            client := connect_to_server();
            append(*request.head, "GET / HTTP/1.0\r\nHost: localhost\r\n");
            assert(send_message_builder(client, *request));
            ok := receive_response(client, *response);
            assert(ok && response.status_code == .HTTP_VERSION_NOT_SUPPORTED, "Expected 505 for HTTP/1.0, got %", response.status_code);
            close_and_reset(*client);

            client = connect_to_server();
            append(*request.head, "GET / FOO/1.1\r\nHost: localhost\r\n");
            assert(send_message_builder(client, *request));
            ok = receive_response(client, *response);
            assert(ok && response.status_code == .BAD_REQUEST, "Expected 400 for a version that isn't HTTP, got %", response.status_code);
            close_and_reset(*client);
        });

        describe("connection lifecycle", #code {
            test("closes the connection after responding to Connection: close", #code {
                client := connect_to_server();
                init_request(*request, .GET, "/", "localhost");
                write_header(*request, "Connection", "keep-alive, Close");
                assert(send_message_builder(client, *request));
                ok := receive_response(client, *response);
                assert(   ok
                       && response.status_code == .OK, "Expected 200, got %", response.status_code);
                assert(!response.keep_alive, "Expected the response to have Connection: close");
                byte: u8;
                n := recv(client, *byte, 1, 0);
                assert(n == 0, "Expected the server to close the connection, recv returned %", n);
                close_and_reset(*client);
            });

            test("keeps the connection alive between requests", #code {
                client := connect_to_server();
                for 1..2 {
                    init_request(*request, .GET, "/", "localhost");
                    assert(send_message_builder(client, *request));
                    ok := receive_response(client, *response);
                    assert(ok && response.status_code == .OK, "Request % on the same connection did not get a 200, got %", it, response.status_code);
                }
                close_and_reset(*client);
            });

            test("keeps serving after a client closes in the middle of a body", #code {
                client := connect_to_server();
                init_request(*request, .POST, "/", "localhost");
                write_header(*request, "Content-Length", "10");
                append(*request.body, "hello");
                assert(send_message_builder(client, *request));
                close_and_reset(*client);

                client = connect_to_server();
                init_request(*request, .GET, "/", "localhost");
                assert(send_message_builder(client, *request));
                ok := receive_response(client, *response);
                assert(ok && response.status_code == .OK, "Expected the server to still respond, got %", response.status_code);
                close_and_reset(*client);
            });
        });

        // test("responds to pipelined requests in order", #code {
        //     client := connect_to_server();
        //     for 1..2 {
        //         init_request(*request, .GET, "/", "localhost");
        //         assert(send_message_builder(client, *request));
        //     }
        //
        //     one_response := "HTTP/1.1 200 OK\r\nContent-Length: 57\r\n\r\nhey, dude!!! this was sent over the worst protocol ever!!";
        //     buffer:   [1024]u8;
        //     received := 0;
        //     n        := 1;
        //     while n > 0 && received < one_response.count * 2 {
        //         n = recv(client, buffer.data + received, xx (buffer.count - received), 0);
        //         if n > 0  received += n;
        //     }
        //     assert(to_string(buffer.data, received) == tprint("%1%1", one_response), "Expected two responses, got:\n%", to_string(buffer.data, received));
        //     close_and_reset(*client);
        // });
        //
        // test("rejects unknown methods with 501", #code {
        //     for start_line: string.["get / HTTP/1.1\r\n", "GETX / HTTP/1.1\r\n"] {
        //         client := connect_to_server();
        //         append(*request.head, start_line);
        //         append(*request.head, "Host: localhost\r\n");
        //         assert(send_message_builder(client, *request));
        //         ok := receive_response(client, *response);
        //         assert(ok && response.status_code == .NOT_IMPLEMENTED, "Expected 501 for %, got %", start_line, response.status_code);
        //         close_and_reset(*client);
        //     }
        // });
        //
        // test("rejects a request without Host with 400", #code {
        //     client := connect_to_server();
        //     init_request(*request, .GET, "/");
        //     assert(send_message_builder(client, *request));
        //     ok := receive_response(client, *response);
        //     assert(ok && response.status_code == .BAD_REQUEST, "Expected 400, got %", response.status_code);
        //     close_and_reset(*client);
        // });
        //
        // test("rejects conflicting Content-Length headers with 400", #code {
        //     client := connect_to_server();
        //     init_request(*request, .POST, "/", "localhost");
        //     write_header(*request, "Content-Length", "3");
        //     write_header(*request, "Content-Length", "4");
        //     append(*request.body, "abcd");
        //     assert(send_message_builder(client, *request));
        //     ok := receive_response(client, *response);
        //     assert(ok && response.status_code == .BAD_REQUEST, "Expected 400, got %", response.status_code);
        //     close_and_reset(*client);
        // });
    });

    describe("httpbin.org requests", #code {
        httpbin, ok := connect("httpbin.org");
        assert(ok, "Could not connect to httpbin.org");

        test("GET to /anything", #code {
            {
                request := create_request(.GET, "/anything", "httpbin.org");
                ok := send_message_builder(httpbin, *request);
                assert(ok, "Should successfully send GET http://httpbin.org/anything");
            }

            {
                response: Message;
                ok := receive_response(httpbin, *response);
                defer free(*response);
                assert(ok && response.kind == .RESPONSE, "Should've receive a response back from GET http://httpbin.org/anything");
                assert(
                    response.status_code == .OK,
                    "Response should have back with 200 as its status code: %",
                    response.status_code
                );
                log("headers: %", response.headers);
                log("body: %", response.body);
            }
        });
    });
}
