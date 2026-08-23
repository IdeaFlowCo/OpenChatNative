import AuthenticationServices
import SwiftUI

struct LoginView: View {
    @EnvironmentObject private var session: SessionStore
    @Environment(\.colorScheme) private var colorScheme

    @State private var email = ""
    @State private var password = ""
    @State private var showingCredentials = false
    @State private var isWorking = false

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color.accentColor.opacity(0.9), Color.indigo],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            ScrollView {
                VStack(spacing: 28) {
                    Spacer(minLength: 56)
                    brand
                    loginCard
                    Text("Your conversations stay in OpenChat and Noos.")
                        .font(.footnote)
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer(minLength: 24)
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 24)
                .frame(maxWidth: .infinity)
            }
        }
    }

    private var brand: some View {
        VStack(spacing: 14) {
            Image(systemName: "bubble.left.and.bubble.right.fill")
                .font(.system(size: 58, weight: .semibold))
                .symbolRenderingMode(.hierarchical)
            Text("OpenChat")
                .font(.system(.largeTitle, design: .rounded, weight: .bold))
            Text("A thoughtful place to talk with people and agents.")
                .font(.headline)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.82))
        }
        .foregroundStyle(.white)
    }

    private var loginCard: some View {
        VStack(spacing: 18) {
            SignInWithAppleButton(.signIn) { request in
                request.requestedScopes = [.fullName, .email]
            } onCompletion: { result in
                Task { await handleAppleResult(result) }
            }
            .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
            .frame(height: 52)
            .clipShape(.rect(cornerRadius: 12))
            .disabled(isWorking)

            HStack {
                Rectangle().frame(height: 1)
                Text("or")
                Rectangle().frame(height: 1)
            }
            .foregroundStyle(.tertiary)
            .font(.caption)

            DisclosureGroup("Use Noos email", isExpanded: $showingCredentials) {
                VStack(spacing: 12) {
                    TextField("Email", text: $email)
                        .textContentType(.username)
                        .keyboardType(.emailAddress)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textFieldStyle(.roundedBorder)

                    SecureField("Password", text: $password)
                        .textContentType(.password)
                        .textFieldStyle(.roundedBorder)

                    Button {
                        isWorking = true
                        Task {
                            await session.signIn(email: email, password: password)
                            isWorking = false
                        }
                    } label: {
                        HStack {
                            if isWorking { ProgressView().controlSize(.small) }
                            Text("Continue with Noos").frame(maxWidth: .infinity)
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(isWorking || email.isEmpty || password.isEmpty)
                }
                .padding(.top, 14)
            }

            if let error = session.errorMessage {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(22)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .shadow(color: .black.opacity(0.14), radius: 30, y: 14)
    }

    private func handleAppleResult(_ result: Result<ASAuthorization, Error>) async {
        guard case let .success(authorization) = result,
              let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
              let tokenData = credential.identityToken,
              let token = String(data: tokenData, encoding: .utf8) else {
            if case let .failure(error) = result,
               (error as? ASAuthorizationError)?.code != .canceled {
                session.errorMessage = error.localizedDescription
            }
            return
        }

        isWorking = true
        await session.signInWithApple(
            identityToken: token,
            givenName: credential.fullName?.givenName,
            familyName: credential.fullName?.familyName,
            email: credential.email
        )
        isWorking = false
    }
}
