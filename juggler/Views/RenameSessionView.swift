//
//  RenameSessionView.swift
//  Juggler
//

import SwiftUI

struct RenameSessionView: View {
    let session: Session
    @Environment(SessionManager.self) private var sessionManager
    @Environment(\.dismiss) private var dismiss

    @State private var customName: String = ""
    @State private var unavailable = false

    var body: some View {
        VStack(spacing: 16) {
            Text("Rename Session")
                .font(.headline)

            TextField("Custom name", text: $customName)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    save(customName)
                }

            VStack(alignment: .leading, spacing: 4) {
                Text("Tab name: \(session.terminalTabName ?? "Unknown")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text("Path: \(session.projectPath)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if unavailable {
                Text("Session No Longer Available")
                    .foregroundStyle(.secondary)
            }

            HStack {
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.escape)

                Spacer()

                Button("Clear") {
                    save(nil)
                }

                Button("Save") {
                    save(customName)
                }
                .keyboardShortcut(.return)
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .frame(width: 300)
        .onAppear {
            customName = session.customName ?? ""
        }
    }

    private func save(_ name: String?) {
        if sessionManager.renameSession(for: session, customName: name) {
            dismiss()
        } else {
            unavailable = true
        }
    }
}
