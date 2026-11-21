#import "Basic";
#import "Socket";
#import "String";

Http_Request_Method :: enum {
    GET; QUERY; HEAD; POST; PUT; DELETE; CONNECT; OPTIONS; TRACE; PATCH;
}
// TO-DO: we currently only support ONE_ONE, support all HTTP versions
Http_Version :: enum {
    ZERO_NINE; ONE; ONE_ONE; TWO; THREE;
}
Http_Status_Code :: enum u16 {
    CONTINUE                        :: 100;
    SWITCHING_PROTOCOLS             :: 101;
    PROCESSING                      :: 102;
    EARLY_HINTS                     :: 103;

    OK                              :: 200;
    CREATED                         :: 201;
    ACCEPTED                        :: 202;
    NON_AUTHORITATIVE_INFORMATION   :: 203;
    NO_CONTENT                      :: 204;
    RESET_CONTENT                   :: 205;
    PARTIAL_CONTENT                 :: 206;
    MULTI_STATUS                    :: 207;
    ALREADY_REPORTED                :: 208;
    IM_USED                         :: 226;

    MULTIPLE_CHOICES                :: 300;
    MOVED_PERMANENTLY               :: 301;
    FOUND                           :: 302;
    SEE_OTHER                       :: 303;
    NOT_MODIFIED                    :: 304;
    USE_PROXY                       :: 305;
    TEMPORARY_REDIRECT              :: 307;
    PERMANENT_REDIRECT              :: 308;

    BAD_REQUEST                     :: 400;
    UNAUTHORIZED                    :: 401;
    PAYMENT_REQUIRED                :: 402;
    FORBIDDEN                       :: 403;
    NOT_FOUND                       :: 404;
    METHOD_NOT_ALLOWED              :: 405;
    NOT_ACCEPTABLE                  :: 406;
    PROXY_AUTHENTICATION_REQUIRED   :: 407;
    REQUEST_TIMEOUT                 :: 408;
    CONFLICT                        :: 409;
    GONE                            :: 410;
    LENGTH_REQUIRED                 :: 411;
    PRECONDITION_FAILED             :: 412;
    CONTENT_TOO_LARGE               :: 413;
    URI_TOO_LONG                    :: 414;
    UNSUPPORTED_MEDIA_TYPE          :: 415;
    RANGE_NOT_SATISFIABLE           :: 416;
    EXPECTATION_FAILED              :: 417;
    IM_A_TEAPOT                     :: 418;
    MISDIRECTED_REQUEST             :: 421;
    UNPROCESSABLE_CONTENT           :: 422;
    LOCKED                          :: 423;
    FAILED_DEPENDENCY               :: 424;
    TOO_EARLY                       :: 425;
    UPGRADE_REQUIRED                :: 426;
    PRECONDITION_REQUIRED           :: 428;
    TOO_MANY_REQUESTS               :: 429;
    REQUEST_HEADER_FIELDS_TOO_LARGE :: 431;
    UNAVAILABLE_FOR_LEGAL_REASONS   :: 451;

    INTERNAL_SERVER_ERROR           :: 500;
    NOT_IMPLEMENTED                 :: 501;
    BAD_GATEWAY                     :: 502;
    SERVICE_UNAVAILABLE             :: 503;
    GATEWAY_TIMEOUT                 :: 504;
    HTTP_VERSION_NOT_SUPPORTED      :: 505;
    VARIANT_ALSO_NEGOTIATES         :: 506;
    INSUFFICIENT_STORAGE            :: 507;
    LOOP_DETECTED                   :: 508;
    NOT_EXTENDED                    :: 510;
    NETWORK_AUTHENTICATION_REQUIRED :: 511;
}

// 16 kilobytes
MAX_HEAD :: 16 * 1024;
Http_Message :: struct {
    kind: enum {
        UNINITIALIZED :: 0; REQUEST; RESPONSE;
    };
    head_buffer: [MAX_HEAD]u8;

    version: Http_Version;
    headers: string;
    body:    string;

    // request properties
    // GET / HTTP/1.1\r\n
    method: Http_Request_Method;
    path:   string;

    // response properties
    // HTTP/1.1 200 OK\r\n
    status_code: Http_Status_Code;
};
Headers_Iterator :: struct {
    message:        *Http_Message;
    head_remainder: string;
    name:           string;
    value:         string;
};
headers_iterator_init :: (iterator: *Headers_Iterator, message: *Http_Message) {
    iterator.message = message;
    iterator.head_remainder = message.headers;
}
headers_iterator_next :: (iterator: *Headers_Iterator) -> bool {
    line_end := find_index_from_left(iterator.head_remainder, "\r\n");
    if line_end <= 0 then return false;
    line                   := slice(iterator.head_remainder, 0, line_end);
    iterator.head_remainder = advance(iterator.head_remainder, line_end + 2);

    colon := find_index_from_left(line, #char ":");
    if colon <= 0 {
        if iterator.message.kind == .REQUEST && !send_error(.BAD_REQUEST) { // malformed header
            log_error("Could not even send the a response back to this bad request.");
        }
        return false;
    }
    iterator.name  = slice(line, 0, colon);
    iterator.value = trim(advance(line, colon + 1));

    return true;
}
headers_iterator_reset :: (iterator: *Headers_Iterator) {
    iterator.head_remainder = iterator.message.headers;
}
// 1 megabyte
MAX_BODY :: 1024 * 1024;
receive_message :: (s: Socket) -> Http_Message, success: bool { // TO-DO: return specific errors for specific handling
    message: Http_Message;

    // first we read the head of the response into a 16KB buffer on the stack
    head_bytes_read := 0;
    head_end        := -1;
    while head_end < 0 {
        n := recv(s, message.head_buffer.data + head_bytes_read, xx (message.head_buffer.count - head_bytes_read), 0);
        if n <= 0 {
            log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
            return message, false;
        }
        from    := max(0, head_bytes_read - 3);
        head_bytes_read += n;
        head_end = find_index_from_left(to_string(message.head_buffer.data, head_bytes_read), "\r\n\r\n", from);
    }
    head := to_string(message.head_buffer.data, head_end + 4);

    head_rest := trim_left(head);
    version: string;
    if begins_with(head_rest, "HTTP/") {
        message.kind = .RESPONSE;

        version_end := find_index_from_left(head_rest, #char " ");
        if version_end == -1 {
            log_error("Could not find the end of the version in the response's start line");
            return message, false;
        }
        version = slice(head_rest, 0, version_end);
        advance(*head_rest, version_end);
        head_rest = trim_left(head_rest);
        result, success, remainder := string_to_int(head_rest, T = u16);
        if !success || !begins_with(remainder, " ") {
            log_error("Could not parse http status code from response %", head_rest);
            return message, false;
        }
        message.status_code = cast(Http_Status_Code)result;
    } else {
        message.kind = .REQUEST;

        request_method_type_info := cast(*Type_Info_Enum) type_info(Http_Request_Method);
        for method_name: request_method_type_info.names {
            if begins_with_nocase(head_rest, method_name) {
                message.method = cast(Http_Request_Method)it_index;
                advance(*head_rest, method_name.count);
            }
        }

        head_rest = trim_left(head_rest);
        line_end   := find_index_from_left(head_rest, "\r\n");
        next_space := find_index_from_left(head_rest, " ");
        if next_space == -1 || next_space > line_end {
            message.path = slice(head_rest, 0, line_end);
        } else {
            message.path = slice(head_rest, 0, next_space);
            version      = trim(slice(head_rest, next_space, line_end - next_space));
        }
    }

    if version == "HTTP/1.1" {
        message.version = .ONE_ONE;
    } else {
        log_error("Unsupported HTTP version: %", version);
        reply_with: Http_Status_Code = ifx begins_with(version, "HTTP/") then .HTTP_VERSION_NOT_SUPPORTED else .BAD_REQUEST;
        if message.kind == .REQUEST && !send_error(reply_with) {
            log_error("Could not even send the a response back to this bad request.");
        }
        return message, false;
    }
    message.headers = advance(head, find_index_from_left(head, "\r\n") + 2);

    content_length:        s64              = -1;
    had_transfer_encoding: bool             = false;
    headers_iterator:      Headers_Iterator;
    headers_iterator_init(*headers_iterator, *message);
    while headers_iterator_next(*headers_iterator) {
        if equal_nocase(headers_iterator.name, "Content-Length") {
            result, ok, remainder := string_to_int(headers_iterator.value, T = s64);
            if !ok || remainder || headers_iterator.value[0] < #char "0" || headers_iterator.value[0] > #char "9" {
                if message.kind == .REQUEST && !send_error(.BAD_REQUEST) {
                    log_error("Could not even send the a response back to this bad request.");
                }
                return message, false;
            }
            content_length = result;
            break;
        } else if equal_nocase(headers_iterator.name, "Transfer-Encoding") {
            had_transfer_encoding = true;
            break;
        }
    }
    if content_length == -1 && had_transfer_encoding {
        // TO-DO(completeness): we should support Transfer-Encoding and the various methods it entails.
        //
        // see https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Transfer-Encoding#chunked
        log_error("Currently, this HTTP implementation is incomplete because it does not support Transfer-Encoding, but rather only Content-Length.");
        return message, false;
    }
    if content_length > MAX_BODY && !had_transfer_encoding {
        log_error("Content-Length exceeeds the maximum % that's accepted for the body's length.", MAX_BODY);
        return message, false;
    }
    message.body = alloc_string(content_length);
    // at this point, we might've already received some data of the body in the case where
    // the head is smaller than the stack buffer we allocate for it
    memcpy(message.body.data, head.data + head.count, min(head_bytes_read - head.count, content_length));
    body_bytes_read := head_bytes_read - head.count;
    while body_bytes_read < message.body.count {
        n := recv(s, message.body.data + body_bytes_read, xx (message.body.count - body_bytes_read), 0);
        if n == -1 {
            log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
            return message, false;
        }
        body_bytes_read += n;
    }

    return message, true;
}

Http_Message_To_Send :: struct {
    body: String_Builder;
    head: String_Builder;
}
init_message_as_request :: (message: *Http_Message_To_Send, path: string, method: Http_Request_Method) {
    init_string_builder(*message.head);
    init_string_builder(*message.body);

    request_method_type_info := cast(*Type_Info_Enum) type_info(Http_Request_Method);
    request_method_name: string;
    for request_method_type_info.values {
        if it == xx method {
            request_method_name = request_method_type_info.names[it_index];
        }
    }
    assert(request_method_name.count != 0);
    print_to_builder(*message.head, "% % HTTP/1.1\r\n", request_method_name, path);
}
init_message_as_response :: (message: *Http_Message_To_Send, status_code: Http_Status_Code) {
    init_string_builder(*message.head);
    init_string_builder(*message.body);

    status_code_type_info := cast(*Type_Info_Enum) type_info(Http_Status_Code);
    status_code_name: string;
    for status_code_type_info.values {
        if it == xx status_code {
            status_code_name = status_code_type_info.names[it_index];
        }
    }
    assert(status_code_name.count != 0);
    print_to_builder(*message.head, "HTTP/1.1 % %\r\n", cast(u16)status_code, status_code_name);
}
write_message_header :: (message: *Http_Message_To_Send, name: string, value: string) {
    print_to_builder(*message.head, "%: %\r\n", name, value);
}
write_message :: (message: *Http_Message_To_Send, body: string) {
    write_message_header(message, "Content-Length", tprint("%", body.count));
    append(*message.body, body);
}
send_all :: (s: Socket, message: string) -> bool {
    sent := 0;
    while sent < message.count {
        n := send(s, message.data + sent, xx (message.count - sent), 0);
        if n == -1 then return false;
        sent += n;
    }
    return true;
}
send_string_builder :: (s: Socket, builder: *String_Builder) -> bool {
    success := true;
    buffer  := get_base_buffer(builder);
    while buffer {
        message: string = ---;
        message.data    = get_buffer_data(buffer);
        message.count   = buffer.count;
        if !send_all(s, message) {
            success = false;
            break;
        }
        buffer = buffer.next;
    }
    return success;
}
send_message :: (s: Socket, message: *Http_Message_To_Send) -> bool {
    if !send_string_builder(s, *message.head) {
        log_error("Could not send the head for this request.");
        return false;
    }
    if !send_all(s, "\r\n") {
        return false;
    }
    if !send_string_builder(s, *message.body) {
        log_error("Could not send the body for this request.");
        return false;
    }
    return true;
}

send_error :: (status_code: Http_Status_Code) -> bool {
    message: Http_Message_To_Send;
    init_message_as_response(*message, status_code);
    return send_message(context.socket, *message);
}

#add_context socket: Socket;

main :: () {
    assert(socket_init(), "Could not init socket");

    server := socket(AF_INET, .STREAM, .TCP);
    bind(server, "127.0.0.1", 3000);
    listen(server, SOMAXCONN);

    print("server is running on port 3000\n");

    context.socket = accept(server);
    message, ok   := receive_message(context.socket);
    assert(ok, "we should receive a message here, man");

    message_to_send: Http_Message_To_Send;
    init_message_as_response(*message_to_send, .OK);
    write_message(*message_to_send, "hey, dude!!! this was sent over the worst protocol ever!!");
    assert(send_message(context.socket, *message_to_send), "could not send response");
}

