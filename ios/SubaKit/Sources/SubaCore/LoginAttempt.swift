import Foundation
import Observation

/// Signs a CLI in: the server runs its login command, and gives the link of the page where the user signs in.
@MainActor @Observable
public final class LoginAttempt {
    public enum Stage: Equatable, Sendable {
        /// The CLI prepares its link, for up to a minute.
        case starting
        /// The user has to sign in on the page. With `takesCode`, the page gives a code to send back.
        case waiting(Login)
        case checking
        case done
        /// In the words of the CLI. `nil`: the server did not answer, or gave up.
        case failed(String?)
    }

    public let backend: String
    /// Null: nothing has been asked yet.
    public private(set) var stage: Stage?
    @ObservationIgnored private let api: API

    static let pace: Duration = .seconds(1.5)

    public init(_ backend: String, api: API) {
        self.backend = backend
        self.api = api
    }

    /// The attempt that already waits on the server: the app was closed while the user was on the page. False when there is none.
    public func resume() async -> Bool {
        guard let login = try? await api.login(backend), login.status == .waiting || login.status == .checking else { return false }
        show(login)
        await follow()
        return true
    }

    /// Returns once it is over, or cancelled with its task.
    public func start(account: String? = nil) async {
        stage = .starting
        do {
            let login = try await api.startLogin(backend, account: account)
            guard stage == .starting else { return }  // the user gave up meanwhile
            show(login)
        } catch {
            guard !Task.isCancelled else { return }
            stage = .failed((error as? APIError)?.message)
            return
        }
        await follow()
    }

    /// The code that the page gave.
    public func give(code: String) async throws {
        _ = try await api.giveLoginCode(backend, code)
        stage = .checking
    }

    /// The server stops waiting for the user.
    public func giveUp() async {
        stage = nil
        try? await api.cancelLogin(backend)
    }

    private func follow() async {
        while stage?.isUnderWay == true, (try? await Task.sleep(for: Self.pace)) != nil {
            do {
                let login = try await api.login(backend)
                if stage?.isUnderWay == true { show(login) }
            } catch let error where !error.isPassing {
                if stage?.isUnderWay == true { stage = .failed(nil) }  // the server has started again, and forgotten it
            } catch {}
        }
    }

    private func show(_ login: Login) {
        stage = switch login.status {
        case .starting: .starting
        case .waiting, .unknown: .waiting(login)
        case .checking: .checking
        case .done: .done
        case .failed: .failed(login.problem)
        case .cancelled: .failed(nil)
        }
    }
}

extension LoginAttempt.Stage {
    var isUnderWay: Bool {
        switch self {
        case .starting, .waiting, .checking: true
        case .done, .failed: false
        }
    }
}
