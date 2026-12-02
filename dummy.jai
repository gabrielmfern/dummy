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
    keep_alive := true;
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
#scope_file
fail :: (reply_with: *Status_Code, status: Status_Code, format: string, args: ..Any) {
    if reply_with.* == .OK {
        log_error(format, ..args);
        reply_with.* = status;
    }
}
#scope_export
receive_head :: (s: Socket, message: *Message) -> reply_with: Status_Code, head: string, head_bytes_read: int {
    reply_with := Status_Code.OK;
    head: string;

    message.kind = .UNINITIALIZED;
    message.version = xx 0;
    message.headers = "";
    message.keep_alive = true;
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
        if n == 0 && head_bytes_read == 0 {
            reply_with = .BAD_REQUEST;
        } else if n <= 0 {
            fail(*reply_with, .BAD_REQUEST, "Received a negative number from recv -- that's not good! %", get_last_socket_error());
        }
        from := max(0, head_bytes_read - 3);
        head_bytes_read += max(n, 0);
        head_end = find_index_from_left(to_string(message.head_buffer.data, head_bytes_read), "\r\n\r\n", from);
    }
    if reply_with == .OK {
        head = to_string(message.head_buffer.data, head_end + 4);
    }
    return reply_with, head, head_bytes_read;
}
receive_request :: (s: Socket, message: *Message) -> reply_with: Status_Code {
    reply_with, head, head_bytes_read := receive_head(s, message);

    message.kind = .REQUEST;

    _, start_line := split_from_left(trim_left(head), "\r\n");
    _, method, target := split_from_left(start_line, #char " ");
    _, path, version := split_from_left(target, #char " ");
    message.path = path;
    version = trim(version);
    if version != "HTTP/1.1" && begins_with(version, "HTTP/") {
        fail(*reply_with, .HTTP_VERSION_NOT_SUPPORTED, "Unsupported HTTP version: %", version);
    }
    if version != "HTTP/1.1" {
        fail(*reply_with, .BAD_REQUEST, "Unsupported HTTP version: %", version);
    }
    message.version = .ONE_ONE;

    known_method := false;
    request_method_type_info := cast(*Type_Info_Enum) type_info(Request_Method);
    for method_name: request_method_type_info.names {
        if method == method_name {
            message.method = cast(Request_Method)it_index;
            known_method = true;
        }
    }
    if !known_method {
        fail(*reply_with, .NOT_IMPLEMENTED, "Unknown request method: %", method);
    }

    if reply_with == .OK {
        reply_with = receive_body(s, message, head, head_bytes_read);
    }
    return reply_with;
}
// Handles the error responses that could be required, the keeping alive and the closing of the
// given socket. Meant to be used in a loop. This is a server-building primitive.
next_request :: (client: Socket, request: *Message) -> bool {
    has_request := request.keep_alive;
    if has_request {
        reply_with := receive_request(client, request);
        if reply_with != .OK {
            response := create_response(reply_with, close = true);
            send_message_builder(client, *response);
            has_request = false;
        }
    }
    // This might run in the next iteration, where request.keep_alive == false, which means that
    // another request would not be received at all, and this just closes and doesn't maintain the
    // request going.
    if !has_request {
        request.keep_alive = true;
        close_and_reset(*client);
    }

    return has_request;
}
receive_response :: (s: Socket, message: *Message) -> ok: bool {
    reply_with, head, head_bytes_read := receive_head(s, message);
    message.kind = .RESPONSE;

    _, version, rest := split_from_left(trim_left(head), #char " ");
    result, parsed, remainder := string_to_int(trim_left(rest), T = u16);
    if !parsed || !begins_with(remainder, " ") {
        fail(*reply_with, .BAD_REQUEST, "Could not parse http status code from response %", rest);
    }
    if version != "HTTP/1.1" {
        fail(*reply_with, .BAD_REQUEST, "Unsupported HTTP version: %", version);
    }
    message.status_code = cast(Status_Code) result;
    message.version     = .ONE_ONE;

    if reply_with == .OK {
        reply_with = receive_body(s, message, head, head_bytes_read);
    }
    return reply_with == .OK;
}
Pending_Bytes :: struct {
    data:  [MAX_HEAD]u8;
    start: int;
    end:   int;
}
receive_line :: (s: Socket, pending: *Pending_Bytes, reply_with: *Status_Code) -> string {
    line: string;

    line_end := find_index_from_left(to_string(pending.data.data + pending.start, pending.end - pending.start), "\r\n");
    while reply_with.* == .OK && line_end < 0 {
        unread := pending.end - pending.start;
        for 0..unread - 1  pending.data[it] = pending.data[pending.start + it];
        pending.start = 0;
        pending.end = unread;

        if pending.end == pending.data.count {
            fail(reply_with, .BAD_REQUEST, "A line in the chunked body is longer than % bytes.", MAX_HEAD);
        }
        n := 0;
        if reply_with.* == .OK {
            n = recv(s, pending.data.data + pending.end, xx (pending.data.count - pending.end), 0);
        }
        if n <= 0 {
            fail(reply_with, .BAD_REQUEST, "Received a negative number from recv -- that's not good! %", get_last_socket_error());
        }
        pending.end += max(n, 0);
        line_end = find_index_from_left(to_string(pending.data.data, pending.end), "\r\n");
    }
    if reply_with.* == .OK {
        line = to_string(pending.data.data + pending.start, line_end);
        pending.start += line_end + 2;
    }
    return line;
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
    host_count := 0;
    headers_iterator: Headers_Iterator;
    headers_iterator_init(*headers_iterator, message);
    while headers_iterator_next(*headers_iterator) {
        if equal_nocase(headers_iterator.name, "Content-Length") {
            result, parsed, remainder := string_to_int(headers_iterator.value, T = s64);
            if     !parsed
                || remainder
                || headers_iterator.value[0] < #char "0"
                || headers_iterator.value[0] > #char "9" {
                fail(*reply_with, .BAD_REQUEST, "Invalid Content-Length: %", headers_iterator.value);
            }
            if content_length != -1 && content_length != result {
                fail(*reply_with, .BAD_REQUEST, "Conflicting Content-Length headers: % and %", content_length, result);
            }
            content_length = result;
        } else if equal_nocase(headers_iterator.name, "Transfer-Encoding") {
            if chunked || !equal_nocase(headers_iterator.value, "chunked") {
                fail(
                    *reply_with, .NOT_IMPLEMENTED,
                    "Only a single Transfer-Encoding of \"chunked\" is supported, got \"%\".",
                    headers_iterator.value
                );
            }
            chunked = true;
        } else if equal_nocase(headers_iterator.name, "Connection") {
            options := headers_iterator.value;
            while options {
                _, option, rest := split_from_left(options, #char ",");
                if equal_nocase(trim(option), "close") {
                    message.keep_alive = false;
                }
                options = rest;
            }
        } else if equal_nocase(headers_iterator.name, "Host") {
            host_count += 1;
        }
    }
    if headers_iterator.malformed {
        fail(*reply_with, .BAD_REQUEST, "Malformed header line.");
    }
    if message.kind == .REQUEST && host_count != 1 {
        fail(*reply_with, .BAD_REQUEST, "A request needs exactly one Host header, got %.", host_count);
    }
    if chunked && content_length != -1 {
        fail(*reply_with, .BAD_REQUEST, "A message can't have both Content-Length and Transfer-Encoding.");
    }
    if content_length > MAX_BODY {
        fail(
            *reply_with, .CONTENT_TOO_LARGE,
            "Content-Length exceeeds the maximum % that's accepted for the body's length.",
            MAX_BODY
        );
    }

    status := cast(u16) message.status_code;
    no_body :=  reply_with != .OK
            || (message.kind == .REQUEST && !chunked && content_length == -1)
            || (message.kind == .RESPONSE && (status < 200 || status == 204 || status == 304));

    if !no_body && !message.body_buffer {
        message.body_buffer = alloc(MAX_BODY);
    }
    message.body.data  = message.body_buffer;
    message.body.count = 0;
    // At this point, we might've already received some data of the body in the case where the
    // head is smaller than the stack buffer we allocate for it.
    early := head_bytes_read - head.count;

    if no_body {
        message.body = "";
    } else if chunked {
        pending: Pending_Bytes;
        pending.end = early;
        memcpy(pending.data.data, head.data + head.count, early);

        last_chunk := false;
        while !last_chunk {
            size_line := receive_line(s, *pending, *reply_with);
            extension := find_index_from_left(size_line, #char ";");
            if extension != -1 {
                size_line.count = extension;
            }
            size_line = trim(size_line);

            size, parsed, remainder := string_to_int(size_line, base = 16);
            if !parsed || remainder || size_line[0] == #char "-" || size_line[0] == #char "+" {
                fail(*reply_with, .BAD_REQUEST, "Invalid chunk size: %", size_line);
            }
            if size_line.count > 7 || message.body.count + size > MAX_BODY {
                fail(*reply_with, .CONTENT_TOO_LARGE, "The chunked body exceeds the maximum % that's accepted for the body's length.", MAX_BODY);
            }
            last_chunk = size == 0 || reply_with != .OK;

            if !last_chunk {
                from_pending := min(size, pending.end - pending.start);
                memcpy(message.body.data + message.body.count, pending.data.data + pending.start, from_pending);
                pending.start      += from_pending;
                message.body.count += from_pending;

                chunk_end := message.body.count + size - from_pending;
                while reply_with == .OK && message.body.count < chunk_end {
                    n := recv(s, message.body.data + message.body.count, xx (chunk_end - message.body.count), 0);
                    if n <= 0 {
                        fail(*reply_with, .BAD_REQUEST, "Received a negative number from recv -- that's not good! %", get_last_socket_error());
                    }
                    message.body.count += max(n, 0);
                }
                if receive_line(s, *pending, *reply_with) {
                    fail(*reply_with, .BAD_REQUEST, "Chunk data is not followed by \\r\\n.");
                }
            }
        }

        while receive_line(s, *pending, *reply_with) {}
    } else if content_length == -1 {
        memcpy(message.body.data, head.data + head.count, early);
        message.body.count = early;
        closed := false;
        while reply_with == .OK && !closed {
            if message.body.count == MAX_BODY {
                fail(*reply_with, .CONTENT_TOO_LARGE, "The body exceeds the maximum % that's accepted for the body's length.", MAX_BODY);
            }
            n := 0;
            if reply_with == .OK {
                n = recv(s, message.body.data + message.body.count, xx (MAX_BODY - message.body.count), 0);
            }
            if n < 0 {
                fail(*reply_with, .BAD_REQUEST, "Received a negative number from recv -- that's not good! %", get_last_socket_error());
            }
            closed = n == 0;
            message.body.count += max(n, 0);
        }
    } else {
        received := min(early, content_length);
        memcpy(message.body.data, head.data + head.count, received);
        while reply_with == .OK && received < content_length {
            n := recv(s, message.body.data + received, xx (content_length - received), 0);
            if n <= 0 {
                fail(*reply_with, .BAD_REQUEST, "Received a negative number from recv -- that's not good! %", get_last_socket_error());
            }
            received += max(n, 0);
        }
        message.body.count = content_length;
    }

    if reply_with != .OK {
        message.body = "";
    }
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
    close := false,
    user_agent := "dummy"
) {
    request.kind = .REQUEST;
    init_string_builder(*request.head);
    init_string_builder(*request.body);
    print_to_builder(*request.head, "% % HTTP/1.1\r\n", method, path);

    if close {
        // Connection: keep-alive is HTTP/1.1's default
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
    close := false,
    user_agent := "dummy",
) {
    init_request(request, method, path, close, user_agent);
    write_header(request, "Host", host);
}
create_request :: (
    method: Request_Method,
    path: string,
    close := false,
    user_agent := "dummy"
) -> Message_Builder {
    builder: Message_Builder;
    init_request(*builder, method, path, close, user_agent);
    return builder;
}
create_request :: (
    method: Request_Method,
    path: string,
    host: string,
    close := false,
    user_agent := "dummy",
) -> Message_Builder {
    builder: Message_Builder;
    init_request(*builder, method, path, host, close, user_agent);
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
    close := false,
    date := true
) {
    response.kind = .RESPONSE;
    init_string_builder(*response.head);
    init_string_builder(*response.body);
    print_to_builder(*response.head, "HTTP/1.1 % %\r\n", cast(u16) status_code, status_code);

    if close {
        // Connection: keep-alive is HTTP/1.1's default
        write_header(response, "Connection", "close");
    }
    if date {
        write_header(response, "Date", utc_date_in_fixdate());
    }
}
create_response :: (status_code: Status_Code, close := false, date := true) -> Message_Builder {
    builder: Message_Builder;
    init_response(*builder, status_code, close, date);
    return builder;
}
write_header :: (builder: *Message_Builder, name: string, value: string) {
    print_to_builder(*builder.head, "%: %\r\n", name, value);
}
#scope_file
#if OS == .LINUX {
    SEND_FLAGS :: MSG.NOSIGNAL;
} else {
    SEND_FLAGS :: cast(MSG) 0;
}
send_all :: (s: Socket, message: string) -> bool {
    ok := true;
    sent := 0;
    while ok && sent < message.count {
        n := send(s, message.data + sent, xx (message.count - sent), SEND_FLAGS);
        if n == -1 {
            ok = false;
        } else {
            sent += n;
        }
    }
    return ok;
}
send_string_builder :: (s: Socket, builder: *String_Builder) -> bool {
    buffer := get_base_buffer(builder);
    while buffer {
        message: string = ---;
        message.data = get_buffer_data(buffer);
        message.count = buffer.count;
        if !send_all(s, message) {
            return false;
        }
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

// URI = scheme ":" ["//" authority] path ["?" query] ["#" fragment]
//                        ^ authority = [userinfo "@"] host [":" port]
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
