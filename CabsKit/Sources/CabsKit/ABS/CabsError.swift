import Foundation

/// Everything that can go wrong talking to an Audiobookshelf server, phrased for the person using the app.
public enum CabsError: Error, Equatable, LocalizedError {
    case invalidAddress
    case notAudiobookshelf
    case serverNotSetUp
    case serverTooOld(version: String)
    case passwordLoginDisabled
    case invalidCredentials
    case tooManyAttempts
    case sessionExpired
    case server(status: Int)
    case network(String)
    case unexpectedResponse
    case unsupportedAudioFormat

    public var errorDescription: String? {
        switch self {
        case .invalidAddress:
            "Enter a server address like https://abs.example.com."
        case .notAudiobookshelf:
            "No Audiobookshelf server answered at that address."
        case .serverNotSetUp:
            "This server hasn't been set up yet. Finish setup in its web app first."
        case .serverTooOld(let version):
            "Cabs needs Audiobookshelf \(AuthService.minimumServerVersion) or newer. This server runs \(version)."
        case .passwordLoginDisabled:
            "This server only allows single sign-on, which Cabs doesn't support yet."
        case .invalidCredentials:
            "Wrong username or password."
        case .tooManyAttempts:
            "Too many sign-in attempts. Wait a few minutes and try again."
        case .sessionExpired:
            "You've been signed out. Sign in again to continue."
        case .server(let status):
            "The server returned an error (\(status))."
        case .network(let message):
            message
        case .unexpectedResponse:
            "The server sent a response Cabs doesn't understand."
        case .unsupportedAudioFormat:
            "This audio format needs the server to convert it while streaming, which Cabs doesn't support yet."
        }
    }
}
