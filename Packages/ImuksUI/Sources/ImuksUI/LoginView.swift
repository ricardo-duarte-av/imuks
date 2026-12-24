import ImuksModels
import SwiftUI

struct LoginView: View {
    private enum Field: Hashable { case server, username, password }

    @Bindable var login: LoginModel
    let build: String
    var onSuccess: () -> Void = {}
    @FocusState private var focus: Field?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField(text: $login.server, prompt: Text(verbatim: "gomuks.example.org")) {
                        Text("Server address", bundle: .module)
                    }
                    .textContentType(.URL)
                    .keyboardType(.URL)
                    .focused($focus, equals: .server)
                    .submitLabel(.next)
                    .accessibilityIdentifier("server")
                    TextField(text: $login.username) { Text("Username", bundle: .module) }
                        .textContentType(.username)
                        .focused($focus, equals: .username)
                        .submitLabel(.next)
                        .accessibilityIdentifier("username")
                    SecureField(text: $login.password) { Text("Password", bundle: .module) }
                        .textContentType(.password)
                        .focused($focus, equals: .password)
                        .submitLabel(.go)
                        .accessibilityIdentifier("password")
                } header: {
                    Text("Log in to your gomuks with the username and password of its web page.", bundle: .module)
                        .textCase(nil)
                } footer: {
                    if let problem = login.problem {
                        Label { text(problem) } icon: { Image(systemName: "exclamationmark.triangle") }
                            .foregroundStyle(.red)
                            .accessibilityIdentifier("problem")
                    }
                }
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .disabled(login.isBusy)

                Section {
                    Button(action: submit) {
                        Group {
                            if login.isBusy { ProgressView() } else { Text("Log in", bundle: .module).fontWeight(.semibold) }
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
                    .disabled(!login.canSubmit)
                    .accessibilityIdentifier("log-in")
                } footer: {
                    Text("Build \(build)", bundle: .module)
                        .frame(maxWidth: .infinity)
                        .padding(.top)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }
            .onSubmit {
                switch focus {
                case .server: focus = .username
                case .username: focus = .password
                default: submit()
                }
            }
            .navigationTitle(Text(verbatim: "imuks"))
        }
    }

    private func submit() {
        focus = nil
        Task { if await login.submit() { onSuccess() } }
    }

    private func text(_ problem: LoginModel.Problem) -> Text {
        switch problem {
        case .invalidAddress: Text("That isn't a valid server address.", bundle: .module)
        case .insecureAddress:
            Text("The address must start with https://, or your password could be read on the way.", bundle: .module)
        case .badCredentials: Text("Wrong username or password.", bundle: .module)
        case .other(let message): Text(verbatim: message)
        }
    }
}
