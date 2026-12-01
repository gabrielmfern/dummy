#import "Basic";
#import "Socket";
#import "String";

Request_Method :: enum {
    GET; QUERY; HEAD; POST; PUT; DELETE; CONNECT; OPTIONS; TRACE; PATCH;
}
// TO-DO: we currently only support ONE_ONE, support all HTTP versions
Version :: enum {
    ZERO_NINE; ONE; ONE_ONE; TWO; THREE;
}
Status_Code :: enum u16 {
    CONTINUE :: 100;
    SWITCHING_PROTOCOLS :: 101;
    PROCESSING :: 102;
    EARLY_HINTS :: 103;

    OK :: 200;
    CREATED :: 201;
    ACCEPTED :: 202;
    NON_AUTHORITATIVE_INFORMATION :: 203;
    NO_CONTENT :: 204;
    RESET_CONTENT :: 205;
    PARTIAL_CONTENT :: 206;
    MULTI_STATUS :: 207;
    ALREADY_REPORTED :: 208;
    IM_USED :: 226;

    MULTIPLE_CHOICES :: 300;
    MOVED_PERMANENTLY :: 301;
    FOUND :: 302;
    SEE_OTHER :: 303;
    NOT_MODIFIED :: 304;
    USE_PROXY :: 305;
    TEMPORARY_REDIRECT :: 307;
    PERMANENT_REDIRECT :: 308;

    BAD_REQUEST :: 400;
    UNAUTHORIZED :: 401;
    PAYMENT_REQUIRED :: 402;
    FORBIDDEN :: 403;
    NOT_FOUND :: 404;
    METHOD_NOT_ALLOWED :: 405;
    NOT_ACCEPTABLE :: 406;
    PROXY_AUTHENTICATION_REQUIRED :: 407;
    REQUEST_TIMEOUT :: 408;
    CONFLICT :: 409;
    GONE :: 410;
    LENGTH_REQUIRED :: 411;
    PRECONDITION_FAILED :: 412;
    CONTENT_TOO_LARGE :: 413;
    URI_TOO_LONG :: 414;
    UNSUPPORTED_MEDIA_TYPE :: 415;
    RANGE_NOT_SATISFIABLE :: 416;
    EXPECTATION_FAILED :: 417;
    IM_A_TEAPOT :: 418;
    MISDIRECTED_REQUEST :: 421;
    UNPROCESSABLE_CONTENT :: 422;
    LOCKED :: 423;
    FAILED_DEPENDENCY :: 424;
    TOO_EARLY :: 425;
    UPGRADE_REQUIRED :: 426;
    PRECONDITION_REQUIRED :: 428;
    TOO_MANY_REQUESTS :: 429;
    REQUEST_HEADER_FIELDS_TOO_LARGE :: 431;
    UNAVAILABLE_FOR_LEGAL_REASONS :: 451;

    INTERNAL_SERVER_ERROR :: 500;
    NOT_IMPLEMENTED :: 501;
    BAD_GATEWAY :: 502;
    SERVICE_UNAVAILABLE :: 503;
    GATEWAY_TIMEOUT :: 504;
    HTTP_VERSION_NOT_SUPPORTED :: 505;
    VARIANT_ALSO_NEGOTIATES :: 506;
    INSUFFICIENT_STORAGE :: 507;
    LOOP_DETECTED :: 508;
    NOT_EXTENDED :: 510;
    NETWORK_AUTHENTICATION_REQUIRED :: 511;
}

// 16 kilobytes
MAX_HEAD :: 16 * 1024;
// 1 megabyte
MAX_BODY :: 1024 * 1024;
Message_Kind :: enum {
    UNINITIALIZED :: 0; REQUEST; RESPONSE;
};
Message :: struct {
    kind: Message_Kind;
    head_buffer: [MAX_HEAD]u8;

    version: Version;
    headers: string;
    body: string;
    body_buffer: *u8;

    // request properties
    // GET / HTTP/1.1\r\n
    method: Request_Method;
    path: string;

    // response properties
    // HTTP/1.1 200 OK\r\n
    status_code: Status_Code;
};
// Ideally you wouldn't use this at all and would just let the operating system free the message,
// but this remains here as an option.
free :: (message: *Message) {
    free(message.body_buffer);
    message.body_buffer = null;
    message.body = "";
}
Headers_Iterator :: struct {
    message: *Message;
    head_remainder: string;
    name: string;
    value: string;
    malformed: bool;
};
headers_iterator_init :: (iterator: *Headers_Iterator, message: *Message) {
    iterator.message = message;
    iterator.head_remainder = message.headers;
}
headers_iterator_next :: (iterator: *Headers_Iterator) -> bool {
    found := false;
    line_end := find_index_from_left(iterator.head_remainder, "\r\n");
    if line_end > 0 {
        line := slice(iterator.head_remainder, 0, line_end);
        iterator.head_remainder = advance(iterator.head_remainder, line_end + 2);

        colon := find_index_from_left(line, #char ":");
        if colon <= 0 {
            iterator.malformed = true;
        } else {
            iterator.name = slice(line, 0, colon);
            iterator.value = trim(advance(line, colon + 1));
            found = true;
        }
    }
    return found;
}
headers_iterator_reset :: (iterator: *Headers_Iterator) {
    iterator.head_remainder = iterator.message.headers;
    iterator.malformed      = false;
}
receive_head :: (s: Socket, message: *Message) -> reply_with: Status_Code, head: string, head_bytes_read: int {
    reply_with := Status_Code.OK;
    head: string;

    message.kind = .UNINITIALIZED;
    message.version = xx 0;
    message.headers = "";
    message.body = "";
    message.method = xx 0;
    message.path = "";
    message.status_code = xx 0;

    // first we read the head of the message into a 16KB buffer on the stack
    head_bytes_read := 0;
    head_end := -1;
    while reply_with == .OK && head_end < 0 {
        n := recv(s,  message.head_buffer.data
                    + head_bytes_read, xx (message.head_buffer.count - head_bytes_read), 0);
        if n <= 0 {
            log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
            reply_with = .BAD_REQUEST;
        } else {
            from := max(0, head_bytes_read - 3);
            head_bytes_read += n;
            head_end = find_index_from_left(
                to_string(message.head_buffer.data, head_bytes_read),
                "\r\n\r\n",
                from
            );
        }
    }
    if reply_with == .OK {
        head = to_string(message.head_buffer.data, head_end + 4);
    }
    return reply_with, head, head_bytes_read;
}
receive_request :: (s: Socket, message: *Message) -> reply_with: Status_Code {
    reply_with, head, head_bytes_read := receive_head(s, message);

    if reply_with == .OK {
        message.kind = .REQUEST;

        head_rest := trim_left(head);
        request_method_type_info := cast(*Type_Info_Enum) type_info(Request_Method);
        for method_name: request_method_type_info.names {
            if begins_with_nocase(head_rest, method_name) {
                message.method = cast(Request_Method)it_index;
                advance(*head_rest, method_name.count);
            }
        }

        version: string;
        head_rest = trim_left(head_rest);
        line_end := find_index_from_left(head_rest, "\r\n");
        next_space := find_index_from_left(head_rest, " ");
        if next_space == -1 || next_space > line_end {
            message.path = slice(head_rest, 0, line_end);
        } else {
            message.path = slice(head_rest, 0, next_space);
            version = trim(slice(head_rest, next_space, line_end - next_space));
        }

        if version == "HTTP/1.1" {
            message.version = .ONE_ONE;
        } else if begins_with(version, "HTTP/") {
            log_error("Unsupported HTTP version: %", version);
            reply_with = .HTTP_VERSION_NOT_SUPPORTED;
        } else {
            log_error("Unsupported HTTP version: %", version);
            reply_with = .BAD_REQUEST;
        }
    }

    if reply_with == .OK {
        reply_with = receive_body(s, message, head, head_bytes_read);
    }
    return reply_with;
}
receive_response :: (s: Socket, message: *Message) -> ok: bool {
    reply_with, head, head_bytes_read := receive_head(s, message);
    ok := reply_with == .OK;

    if ok {
        message.kind = .RESPONSE;

        head_rest   := trim_left(head);
        version_end := find_index_from_left(head_rest, #char " ");
        if version_end == -1 {
            log_error("Could not find the end of the version in the response's start line");
            ok = false;
        } else {
            version := slice(head_rest, 0, version_end);
            advance(*head_rest, version_end);
            head_rest = trim_left(head_rest);
            result, parsed, remainder := string_to_int(head_rest, T = u16);
            if !parsed || !begins_with(remainder, " ") {
                log_error("Could not parse http status code from response %", head_rest);
                ok = false;
            } else if version != "HTTP/1.1" {
                log_error("Unsupported HTTP version: %", version);
                ok = false;
            } else {
                message.status_code = cast(Status_Code)result;
                message.version     = .ONE_ONE;
            }
        }
    }

    if ok {
        ok = receive_body(s, message, head, head_bytes_read) == .OK;
    }
    return ok;
}
Pending_Bytes :: struct {
    data:  [MAX_HEAD]u8;
    start: int;
    end:   int;
}
receive_line :: (s: Socket, pending: *Pending_Bytes) -> reply_with: Status_Code, line: string {
    reply_with := Status_Code.OK;
    line: string;

    line_end := find_index_from_left(to_string(pending.data.data + pending.start, pending.end - pending.start), "\r\n");
    while reply_with == .OK && line_end < 0 {
        unread := pending.end - pending.start;
        for 0..unread - 1  pending.data[it] = pending.data[pending.start + it];
        pending.start = 0;
        pending.end = unread;

        if pending.end == pending.data.count {
            log_error("A line in the chunked body is longer than % bytes.", MAX_HEAD);
            reply_with = .BAD_REQUEST;
        } else {
            n := recv(s, pending.data.data + pending.end, xx (pending.data.count - pending.end), 0);
            if n <= 0 {
                log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
                reply_with = .BAD_REQUEST;
            } else {
                pending.end += n;
                line_end = find_index_from_left(to_string(pending.data.data, pending.end), "\r\n");
            }
        }
    }
    if reply_with == .OK {
        line = to_string(pending.data.data + pending.start, line_end);
        pending.start += line_end + 2;
    }
    return reply_with, line;
}
receive_body :: (
    s: Socket,
    message: *Message,
    head: string,
    head_bytes_read: int
) -> reply_with: Status_Code {
    reply_with := Status_Code.OK;

    message.headers = advance(head, find_index_from_left(head, "\r\n") + 2);

    content_length: s64 = -1;
    chunked: bool = false;
    headers_iterator: Headers_Iterator;
    headers_iterator_init(*headers_iterator, message);
    while headers_iterator_next(*headers_iterator) {
        if equal_nocase(headers_iterator.name, "Content-Length") {
            result, parsed, remainder := string_to_int(headers_iterator.value, T = s64);
            if     !parsed
                || remainder
                || headers_iterator.value[0] < #char "0"
                || headers_iterator.value[0] > #char "9" {
                log_error("Invalid Content-Length: %", headers_iterator.value);
                reply_with = .BAD_REQUEST;
            } else {
                content_length = result;
            }
        } else if equal_nocase(headers_iterator.name, "Transfer-Encoding") {
            if chunked || !equal_nocase(headers_iterator.value, "chunked") {
                log_error(
                    "Only a single Transfer-Encoding of \"chunked\" is supported, got \"%\".",
                    headers_iterator.value
                );
                reply_with = .NOT_IMPLEMENTED;
            }
            chunked = true;
        }
    }
    if headers_iterator.malformed {
        reply_with = .BAD_REQUEST;
    }
    if reply_with == .OK && chunked && content_length != -1 {
        log_error("A message can't have both Content-Length and Transfer-Encoding.");
        reply_with = .BAD_REQUEST;
    }
    if reply_with == .OK && content_length > MAX_BODY {
        log_error(
            "Content-Length exceeeds the maximum % that's accepted for the body's length.",
            MAX_BODY
        );
        reply_with = .CONTENT_TOO_LARGE;
    }

    status := cast(u16) message.status_code;
    no_body := message.kind == .REQUEST && !chunked && content_length == -1;
    if message.kind == .RESPONSE && (status < 200 || status == 204 || status == 304) no_body = true;

    if reply_with == .OK && !no_body && !message.body_buffer {
        message.body_buffer = alloc(MAX_BODY);
    }

    if reply_with != .OK || no_body {
        message.body = "";
    } else if !chunked && content_length == -1 {
        message.body.data = message.body_buffer;
        body_count := head_bytes_read - head.count;
        memcpy(message.body.data, head.data + head.count, body_count);
        closed := false;
        while reply_with == .OK && !closed {
            if body_count == MAX_BODY {
                log_error("The body exceeds the maximum % that's accepted for the body's length.", MAX_BODY);
                reply_with = .CONTENT_TOO_LARGE;
            } else {
                n := recv(s, message.body.data + body_count, xx (MAX_BODY - body_count), 0);
                if n == 0 {
                    closed = true;
                } else if n < 0 {
                    log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
                    reply_with = .BAD_REQUEST;
                } else {
                    body_count += n;
                }
            }
        }
        message.body.count = body_count;
    } else if chunked {
        pending: Pending_Bytes;
        pending.end = head_bytes_read - head.count;
        memcpy(pending.data.data, head.data + head.count, pending.end);

        message.body.data = message.body_buffer;
        body_count  := 0;
        last_chunk  := false;
        while reply_with == .OK && !last_chunk {
            size_line: string;
            reply_with, size_line = receive_line(s, *pending);
            if reply_with == .OK {
                extension := find_index_from_left(size_line, #char ";");
                if extension != -1  size_line.count = extension;
                size_line = trim(size_line);

                size, parsed, remainder := string_to_int(size_line, base = 16);
                if !parsed || remainder || size_line[0] == #char "-" || size_line[0] == #char "+" {
                    log_error("Invalid chunk size: %", size_line);
                    reply_with = .BAD_REQUEST;
                } else if size_line.count > 7 || body_count + size > MAX_BODY {
                    log_error("The chunked body exceeds the maximum % that's accepted for the body's length.", MAX_BODY);
                    reply_with = .CONTENT_TOO_LARGE;
                } else if size == 0 {
                    last_chunk = true;
                } else {
                    from_pending := min(size, pending.end - pending.start);
                    memcpy(message.body.data + body_count, pending.data.data + pending.start, from_pending);
                    pending.start += from_pending;
                    body_count    += from_pending;

                    chunk_end := body_count + size - from_pending;
                    while reply_with == .OK && body_count < chunk_end {
                        n := recv(s, message.body.data + body_count, xx (chunk_end - body_count), 0);
                        if n <= 0 {
                            log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
                            reply_with = .BAD_REQUEST;
                        } else {
                            body_count += n;
                        }
                    }

                    if reply_with == .OK {
                        after_data: string;
                        reply_with, after_data = receive_line(s, *pending);
                        if reply_with == .OK && after_data {
                            log_error("Chunk data is not followed by \\r\\n.");
                            reply_with = .BAD_REQUEST;
                        }
                    }
                }
            }
        }

        trailers_done := false;
        while reply_with == .OK && !trailers_done {
            trailer: string;
            reply_with, trailer = receive_line(s, *pending);
            trailers_done = !trailer;
        }

        message.body.count = body_count;
    } else {
        message.body.data  = message.body_buffer;
        message.body.count = content_length;
        // At this point, we might've already received some data of the body in the case where the
        // head is smaller than the stack buffer we allocate for it.
        memcpy(message.body.data, head.data + head.count, min(head_bytes_read - head.count, content_length));
        body_bytes_read := head_bytes_read - head.count;
        while reply_with == .OK && body_bytes_read < message.body.count {
            n := recv(s, message.body.data + body_bytes_read, xx (message.body.count - body_bytes_read), 0);
            if n <= 0 {
                log_error("Received a negative number from recv -- that's not good! %", get_last_socket_error());
                reply_with = .BAD_REQUEST;
            } else {
                body_bytes_read += n;
            }
        }
    }

    if reply_with != .OK  message.body = "";
    return reply_with;
}

Message_Builder :: struct {
    kind: Message_Kind;
    // To write to this, just use print_to_builder or append from the String_Builder module.
    body: String_Builder;
    head: String_Builder;
}
reset :: (builder: *Message_Builder) {
    reset(*builder.head);
    reset(*builder.body);
}
init_request :: (
    request: *Message_Builder,
    method: Request_Method,
    path: string,
    keep_alive := true,
    user_agent := "dummy"
) {
    request.kind = .REQUEST;
    init_string_builder(*request.head);
    init_string_builder(*request.body);
    print_to_builder(*request.head, "% % HTTP/1.1\r\n", method, path);

    // Keep alive is HTTP/1.1's default
    if !keep_alive {
        write_header(request, "Connection", "close");
    }
    if user_agent {
        write_header(request, "User-Agent", user_agent);
    }
}
init_request :: (
    request: *Message_Builder,
    method: Request_Method,
    path: string,
    host: string,
    keep_alive := true,
    user_agent := "dummy",
) {
    init_request(request, method, path, keep_alive, user_agent);
    write_header(request, "Host", host);
}
create_request :: (
    method: Request_Method,
    path: string,
    keep_alive := true,
    user_agent := "dummy"
) -> Message_Builder {
    builder: Message_Builder;
    init_request(*builder, method, path, keep_alive, user_agent);
    return builder;
}
create_request :: (
    method: Request_Method,
    path: string,
    host: string,
    keep_alive := true,
    user_agent := "dummy",
) -> Message_Builder {
    builder: Message_Builder;
    init_request(*builder, method, path, host, keep_alive, user_agent);
    return builder;
}
// HTTP IMF-fixdate format. See
// https://developer.mozilla.org/en-US/docs/Web/HTTP/Reference/Headers/Date
utc_date_in_fixdate :: () -> string {
    DAYS :: string.["Sun", "Mon", "Tue", "Wed", "Thu", "Fri", "Sat"];
    MONTHS :: string.["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"];
    ct := to_calendar(current_time_consensus(), .UTC);
    two_digits :: (n: s8) -> FormatInt #expand {
        return formatInt(n, minimum_digits = 2);
    }
    return tprint(
        "%, % % % %:%:% GMT",
        DAYS[ct.day_of_week_starting_at_0],
        two_digits(ct.day_of_month_starting_at_0 + 1),
        MONTHS[ct.month_starting_at_0],
        ct.year,
        two_digits(ct.hour), two_digits(ct.minute), two_digits(ct.second)
    );
}
init_response :: (
    response: *Message_Builder,
    status_code: Status_Code,
    keep_alive := true,
    date := true
) {
    response.kind = .RESPONSE;
    init_string_builder(*response.head);
    init_string_builder(*response.body);
    print_to_builder(*response.head, "HTTP/1.1 % %\r\n", cast(u16) status_code, status_code);

    // Keep alive is HTTP/1.1's default
    if !keep_alive {
        write_header(response, "Connection", "close");
    }
    if date {
        write_header(response, "Date", utc_date_in_fixdate());
    }
}
create_response :: (status_code: Status_Code, keep_alive := true, date := true) -> Message_Builder {
    builder: Message_Builder;
    init_response(*builder, status_code, keep_alive, date);
    return builder;
}
write_header :: (builder: *Message_Builder, name: string, value: string) {
    print_to_builder(*builder.head, "%: %\r\n", name, value);
}
#scope_file
send_all :: (s: Socket, message: string) -> bool {
    ok := true;
    sent := 0;
    while ok && sent < message.count {
        n := send(s, message.data + sent, xx (message.count - sent), 0);
        if n == -1 ok = false;
        else sent += n;
    }
    return ok;
}
send_string_builder :: (s: Socket, builder: *String_Builder) -> bool {
    buffer := get_base_buffer(builder);
    while buffer {
        message: string = ---;
        message.data = get_buffer_data(buffer);
        message.count = buffer.count;
        if !send_all(s, message) return false;
        buffer = buffer.next;
    }
    return true;
}
#scope_export
// Sends a request or a response.
send_message_builder :: (s: Socket, builder: *Message_Builder) -> bool {
    defer reset(builder);
    body_count := builder_string_length(*builder.body);
    if builder.kind == .RESPONSE {
        print_to_builder(*builder.head, "Content-Length: %\r\n", body_count);
    }
    append(*builder.head, "\r\n");
    if !send_string_builder(s, *builder.head) {
        log_error("Could not send the head for this request.");
        return false;
    }
    if !send_string_builder(s, *builder.body) {
        log_error("Could not send the body for this request.");
        return false;
    }
    return true;
}
send_error :: (s: Socket, status_code: Status_Code) -> bool {
    response := create_response(status_code);
    return send_message_builder(s, *response);
}

HTTP_PORT :: "80";
HTTPS_PORT :: "443";

// Authority is the host name, but it can also include a port at the end. Basically what comes after
// `http://` and before the path `/`.
//
// Https is not supported.
connect :: (authority: string) -> Socket, ok: bool {
    // TO-DO: support HTTPs, that's a basic standard for the web today.
    s := INVALID_SOCKET;
    ok := true;
    has_port, host, port := split_from_left(authority, #char ":");
    if !has_port {
        host = authority;
        port = HTTP_PORT;
    }
    hints: addrinfo;
    hints.ai_family = AF_INET;
    hints.ai_socktype = .STREAM;
    addresses: *addrinfo;
    resolve_error := getaddrinfo(temp_c_string(host), temp_c_string(port), *hints, *addresses);
    if resolve_error == 0 {
        defer freeaddrinfo(addresses);

        address := addresses;
        while address {
            s = socket(address.ai_family, xx address.ai_socktype, xx address.ai_protocol);
            if     s != INVALID_SOCKET
                && connect(s, address.ai_addr, xx address.ai_addrlen) == 0 {
                break;
            }
            close_and_reset(*s);
            address = address.ai_next;
        }
        if address {
            timeout_ms: u32 = 1000;
            setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, cast(*u8) *timeout_ms, size_of(u32));
        } else {
            log_error("Could not connect to %:%: %", host, port, get_last_socket_error());
            ok = false;
        }
    } else {
        #if OS == .WINDOWS {
            log_error("Could not resolve %: %", host, resolve_error);
        } else {
            log_error("Could not resolve %: %", host, to_string(gai_strerror(resolve_error)));
        }
        ok = false;
    }
    return s, ok;
}
