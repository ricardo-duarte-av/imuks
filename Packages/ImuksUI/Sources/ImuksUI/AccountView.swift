import ImuksModels
import SwiftUI

struct AccountView: View {
    let account: AccountModel
    let login: LoginModel
    let build: String
    @Environment(\.dismiss) private var dismiss
    @State private var asksToSignOut = false
    @State private var logsInAgain = false
    @State private var isSigningOut = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 16) {
                        AvatarView(
                            id: account.rooms.profile?.userID ?? account.username, name: name,
                            mxc: account.rooms.profile?.avatar, size: 64
                        )
                        VStack(alignment: .leading) {
                            Text(verbatim: name).font(.title2).fontWeight(.semibold)
                            if let userID = account.rooms.profile?.userID {
                                Text(verbatim: userID).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                Section {
                    LabeledContent { Text(verbatim: account.serverName) } label: { Text("Server", bundle: .module) }
                    LabeledContent {
                        if account.status == .live {
                            Text("Connected", bundle: .module)
                        } else {
                            StatusText.text(account.status)
                        }
                    } label: {
                        Text("Status", bundle: .module)
                    }
                    if account.status == .loginRejected {
                        Button {
                            login.server = account.graph.account.server.absoluteString
                            login.username = account.username
                            logsInAgain = true
                        } label: {
                            Text("Log in again", bundle: .module)
                        }
                    }
                } footer: {
                    if account.status == .loginRejected {
                        Text("Your gomuks no longer accepts the saved password.", bundle: .module)
                    }
                }
                Section {
                    Button(role: .destructive) { asksToSignOut = true } label: { Text("Sign out", bundle: .module) }
                        .disabled(isSigningOut)
                        .confirmationDialog(
                            Text("Sign out?", bundle: .module), isPresented: $asksToSignOut, titleVisibility: .visible
                        ) {
                            Button(role: .destructive, action: signOut) { Text("Sign out", bundle: .module) }
                        } message: {
                            Text("Messages that haven't been sent yet will be lost.", bundle: .module)
                        }
                } footer: {
                    Text("Build \(build)", bundle: .module)
                }
            }
            .navigationTitle(Text("Account", bundle: .module))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { Button(role: .close) { dismiss() } }
            }
            .sheet(isPresented: $logsInAgain) {
                LoginView(login: login, build: build) { logsInAgain = false }
            }
        }
    }

    private var name: String { account.rooms.profile?.name ?? account.username }

    private func signOut() {
        isSigningOut = true
        Task {
            try? await account.signOut()
            isSigningOut = false
        }
    }
}
