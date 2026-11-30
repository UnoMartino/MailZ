import Foundation

nonisolated struct MailCredentials: Sendable {
    var host: String
    var port: Int
    var tlsMode: TLSMode
    var username: String
    var password: String
}
