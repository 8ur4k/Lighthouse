import Foundation

let labArgs = CommandLine.arguments
if labArgs.contains("--net-selftest") { exit(NetSelfTest.run() ? 0 : 1) }
print("usage: WatchtowerLab --net-selftest")
