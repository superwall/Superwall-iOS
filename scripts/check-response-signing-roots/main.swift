// Compiled by scripts/check-response-signing-roots.sh together with the SDK's response-signing
// sources, so the roots are checked by the same decoder the SDK trusts them with. It's a
// command-line program, so it prints rather than logging through the SDK's Logger.
// swiftlint:disable disable_print
import Foundation

let problems = ResponseSigningRoots.releaseProblems(
  active: ResponseSigningRoots.active,
  standby: ResponseSigningRoots.standby
)
if problems.isEmpty {
  print("Both response-signing roots are embedded and decode.")
  exit(0)
}
let file = "Sources/SuperwallKit/Network/Response Signing/ResponseSigningRoots.swift"
for problem in problems {
  print("::error file=\(file)::ResponseSigningRoots: \(problem)")
}
exit(1)
