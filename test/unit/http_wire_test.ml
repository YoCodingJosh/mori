(* HTTP as std/http writes and reads it (D0092): where a URL points, when a request or a
   response has all arrived, and what a server sends. *)

module W = Mori_interp.Http_wire

let show_target url =
  match W.target url with
  | Ok t -> Printf.printf "%s -> host %s, port %d, path %s\n" url t.host t.port t.path
  | Error why -> Printf.printf "%s -> `%s` %s\n" url url why

let%expect_test "where a URL points" =
  List.iter show_target
    [
      "http://localhost:8080/links";
      "http://Example.COM";
      "http://example.com?q=1";
      "http://example.com:80/a?b=c#frag";
      "http://[::1]:9000/x";
      "http://[::1]";
      "http://example.com:99999/";
      "http://:80/";
      "https://example.com/";
      "ftp://example.com/";
      "http://user:pw@example.com/";
    ];
  [%expect
    {|
    http://localhost:8080/links -> host localhost, port 8080, path /links
    http://Example.COM -> host example.com, port 80, path /
    http://example.com?q=1 -> host example.com, port 80, path /?q=1
    http://example.com:80/a?b=c#frag -> host example.com, port 80, path /a?b=c
    http://[::1]:9000/x -> host ::1, port 9000, path /x
    http://[::1] -> host ::1, port 80, path /
    http://example.com:99999/ -> `http://example.com:99999/` is not an http URL
    http://:80/ -> `http://:80/` is not an http URL
    https://example.com/ -> `https://example.com/` needs TLS, which std/http does not have yet
    ftp://example.com/ -> `ftp://example.com/` is not an http URL
    http://user:pw@example.com/ -> `http://user:pw@example.com/` has a user name, which std/http does not send
    |}]

let show_request text =
  match W.read_request text with
  | Ok None -> print_endline "still arriving"
  | Ok (Some r) -> Printf.printf "%s %s, body %S\n" r.meth r.path r.body
  | Error code -> Printf.printf "refused with %d\n" code

let%expect_test "when a request has arrived" =
  List.iter show_request
    [
      "GET / HTTP/1.1\r\nHost: x\r\n";
      "GET /a?b HTTP/1.1\r\nHost: x\r\n\r\n";
      "POST /links HTTP/1.1\r\nContent-Length: 6\r\n\r\nfor";
      "POST /links HTTP/1.1\r\ncontent-length: 6\r\n\r\nforest and more";
      "PROPFIND / HTTP/1.0\n\n";
      "GET /\r\n\r\n";
      "GET / HTTP/1.1\r\nno colon here\r\n\r\n";
      "POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n";
      "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n";
      Printf.sprintf "POST / HTTP/1.1\r\nContent-Length: %d\r\n\r\n" (W.max_body + 1);
      "GET / HTTP/1.1\r\nX: " ^ String.make W.max_head 'a';
    ];
  [%expect
    {|
    still arriving
    GET /a?b, body ""
    still arriving
    POST /links, body "forest"
    PROPFIND /, body ""
    refused with 400
    refused with 400
    refused with 400
    refused with 501
    refused with 413
    refused with 431
    |}]

let show_response text ~ended =
  match W.read_response text ~ended with
  | Ok None -> print_endline "still arriving"
  | Ok (Some r) ->
      Printf.printf "%d with %d headers, body %S\n" r.code (List.length r.fields) r.text
  | Error why -> Printf.printf "the answer %s\n" why

let%expect_test "when a response has arrived" =
  let head = "HTTP/1.1 200 OK\r\nContent-Length: 5\r\n\r\n" in
  show_response (head ^ "fore") ~ended:false;
  show_response (head ^ "fore") ~ended:true;
  show_response (head ^ "forest") ~ended:false;
  show_response "HTTP/1.1 302 Found\r\nLocation: /x\r\n\r\nno length" ~ended:false;
  show_response "HTTP/1.1 302 Found\r\nLocation: /x\r\n\r\nno length" ~ended:true;
  show_response "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n5\r\n" ~ended:false;
  show_response "SSH-2.0-OpenSSH\r\n\r\n" ~ended:false;
  show_response "HTTP/1.1 2000 Huge\r\n\r\n" ~ended:true;
  show_response "HTTP/1.1 200" ~ended:true;
  [%expect
    {|
    still arriving
    the answer ended before its body did
    200 with 1 headers, body "fores"
    still arriving
    302 with 1 headers, body "no length"
    the answer sends its body in chunks, which std/http does not read yet
    the answer is not an HTTP response
    the answer is not an HTTP response
    the answer is not an HTTP response
    |}]

let%expect_test "what a server sends" =
  print_string
    (W.response_text
       {
         code = 302;
         fields =
           [ ("Location", "https://example.com"); ("content-length", "99"); ("Connection", "keep") ];
         text = "";
       });
  print_string (W.response_text { code = 599; fields = []; text = "odd" });
  print_newline ();
  print_string
    (W.request_text ~meth:"POST"
       { host = "localhost"; port = 8080; path = "/links" }
       ~headers:[ ("Content-Type", "text/plain") ]
       ~body:"forest");
  [%expect
    {|
    HTTP/1.1 302 Found
    Location: https://example.com
    Content-Length: 0
    Connection: close

    HTTP/1.1 599
    Content-Length: 3
    Connection: close

    odd
    POST /links HTTP/1.1
    Host: localhost:8080
    Content-Type: text/plain
    Content-Length: 6
    Connection: close

    forest
    |}]

let%expect_test "text that would add a line is refused" =
  let show what valid texts =
    List.iter (fun t -> Printf.printf "%s %S: %b\n" what t (valid t)) texts
  in
  show "name" W.valid_name
    [ "X-User"; "a!#$%&'*+-.^_`|~9"; ""; "a b"; "a:"; "a\r"; "a\n"; "a\000"; "\xc3\xa9" ];
  show "value" W.valid_value [ ""; "a b\tc"; "\xc3\xa9"; "a\r"; "a\n"; "a\000"; "\127" ];
  show "url" W.valid_url
    [ "http://x/\xc3\xa9"; "http://x/a b"; "x\t"; "x\r"; "x\n"; "x\000"; "x\127" ];
  [%expect
    {|
    name "X-User": true
    name "a!#$%&'*+-.^_`|~9": true
    name "": false
    name "a b": false
    name "a:": false
    name "a\r": false
    name "a\n": false
    name "a\000": false
    name "\195\169": false
    value "": true
    value "a b\tc": true
    value "\195\169": true
    value "a\r": false
    value "a\n": false
    value "a\000": false
    value "\127": false
    url "http://x/\195\169": true
    url "http://x/a b": false
    url "x\t": false
    url "x\r": false
    url "x\n": false
    url "x\000": false
    url "x\127": false
    |}]

let%expect_test "methods as std/http names them" =
  List.iter
    (fun m -> print_endline (Mori_interp.Debug_text.value (Mori_interp.Prims_http.method_value m)))
    [ "GET"; "post"; "OPTIONS"; "PROPFIND"; "brew" ];
  [%expect {|
    Get
    Post
    Options
    Other("PROPFIND")
    Other("BREW")
    |}]
