import Foundation

// RedirectRequest.parse: what the sign-in listener on 127.0.0.1 accepts as the browser's
// answer. Any program on the Mac can send it requests, so repeated, conflicting and odd
// parameters must never be taken as an answer, and one value must never be picked over another.
var failures = 0
func check(_ ok: Bool, _ what: String) { print((ok ? "ok   " : "FAIL ") + what); if !ok { failures += 1 } }
func parse(_ target: String, method: String = "GET") -> RedirectRequest.Kind {
    RedirectRequest.parse(Data("\(method) \(target) HTTP/1.1\r\nHost: 127.0.0.1:51234\r\n\r\n".utf8))
}
let state = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
let code = "4/0AeanS0Zt-Example_code.123"

check(parse("/?code=\(code)&state=\(state)&scope=email") == .answer(["code": code, "state": state, "scope": "email"]), "a normal Google answer")
check(parse("/?code=M.C532_BAY.2.U.8f2a!x$y&state=\(state)&session_state=abc") != .malformed, "a Microsoft-style code")
check(parse("/?error=access_denied&error_description=The+user+said+no&state=\(state)") == .answer(["error": "access_denied", "error_description": "The+user+said+no", "state": state]), "a refusal")

// Parameter pollution: any repeat is malformed, whichever value comes first.
check(parse("/?code=\(code)&code=attacker&state=\(state)") == .malformed, "code twice: malformed")
check(parse("/?code=\(code)&state=attacker&state=\(state)") == .malformed, "state twice (the real one second): malformed")
check(parse("/?code=\(code)&state=\(state)&state=\(state)") == .malformed, "state twice with the same value: malformed")
check(parse("/?code=\(code)&Code=other&state=\(state)") == .malformed, "code and Code: malformed")
check(parse("/?code=\(code)&state=\(state)&scope=a&scope=b") == .malformed, "an unused parameter twice: malformed too")
check(parse("/?code=\(code)&error=access_denied&state=\(state)") == .malformed, "code and error together: malformed")
check(parse("/?code=\(code)&state=\(state)&code") == .malformed, "a repeat with no value: malformed")

// Values: characters and length.
check(parse("/?code=&state=\(state)") == .malformed, "an empty code: malformed")
check(parse("/?code=abc%20def&state=\(state)") == .malformed, "a space in the code: malformed")
check(parse("/?code=abc%22def&state=\(state)") == .malformed, "a quote in the code: malformed")
check(parse("/?code=\(String(repeating: "a", count: 5000))&state=\(state)") == .malformed, "a 5,000-character code: malformed")
check(parse("/?code=\(code)&state=abc%2Fdef") == .malformed, "a state that isn't base64url: malformed")
check(parse("/?error=access%20denied") == .malformed, "an error code with a space: malformed")
check(parse("/?error=access_denied&error_description=line%0Abreak") == .malformed, "a control character in the description: malformed")

// Not an answer at all.
check(parse("/favicon.ico") == .other, "/favicon.ico: not found")
check(parse("/elsewhere?code=\(code)&state=\(state)") == .other, "another path, even with a code: not found")
check(parse("/?code=\(code)&state=\(state)", method: "POST") == .other, "a POST: not found")
check(parse("/") == .other, "no parameters: not found")
check(RedirectRequest.parse(Data("GET /?code=\(code) HTTP/1.1 extra\r\n\r\n".utf8)) == .other, "a request line with extra parts: not found")
check(RedirectRequest.parse(Data("garbage".utf8)) == .other, "garbage: not found")

print(failures == 0 ? "all checks passed" : "\(failures) failed")
exit(failures == 0 ? 0 : 1)
