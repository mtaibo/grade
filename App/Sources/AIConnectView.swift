import SwiftUI

/// Cuenta → Conectar con IA: the opt-in switch, linking an AI with a six-digit code, personal
/// tokens for clients without sign-in, and the list of what's connected (each one revocable).
struct AIConnectView: View {
    @Environment(AIConnection.self) private var connection
    @State private var pairing: AIConnection.PairingCode?
    @State private var newToken: AIConnection.NewToken?
    @State private var isNamingToken = false
    @State private var tokenName = ""
    @State private var isConfirmingOff = false
    @State private var copied: String?

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(
                    get: { connection.isEnabled },
                    set: { on in
                        if on {
                            Task { await connection.enable(); await connection.loadTokens() }
                        } else {
                            isConfirmingOff = true
                        }
                    }
                )) {
                    Label("Conectar con IA", systemImage: "sparkles")
                }
                .disabled(connection.isWorking)
            } footer: {
                Text("Guarda en el servidor de Grade una copia sincronizada de tus asignaturas, notas, fechas y expediente, para que una IA que tú vincules (Claude, ChatGPT…) pueda consultarlos o proponer cambios si lo permites. Se actualiza sola cuando cambias algo. Al desactivarlo se borra la copia y se desconectan todas las IAs.")
            }

            if connection.isEnabled {
                Section {
                    Toggle(isOn: Binding(
                        get: { connection.allowsChanges },
                        set: { allows in Task { await connection.setAllowsChanges(allows) } }
                    )) {
                        Label("Permitir cambios", systemImage: "square.and.pencil")
                    }
                    ForEach(connection.changes.log.prefix(20)) { change in
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(change.summary)
                                    .strikethrough(change.isUndone)
                                    .foregroundStyle(change.isUndone ? .secondary : .primary)
                                Text("\(change.clientName) · \(change.date.formatted(.relative(presentation: .named)))\(change.isUndone ? " · deshecho" : "")")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if !change.isUndone {
                                Button("Deshacer") { connection.changes.undo(change) }
                                    .buttonStyle(.borderless)
                                    .font(.callout)
                            }
                        }
                    }
                } header: {
                    Text("Cambios de la IA")
                } footer: {
                    Text(connection.allowsChanges
                         ? "La IA puede poner notas y fechas, cambiar las notas de una asignatura, añadir asignaturas y clases o cambiar una clase un día. Grade los aplica en cuanto se abre (al momento si ya lo está) y aquí puedes deshacer cada uno."
                         : "La IA solo puede leer tus datos.")
                }

                Section {
                    copyRow(title: "Dirección del conector", value: AIConnection.mcpURL.absoluteString)
                    if let pairing {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let left = Int(pairing.expiresAt.timeIntervalSince(context.date))
                            if left > 0 {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(Self.formatted(pairing.code))
                                        .font(.system(size: 40, weight: .bold, design: .rounded))
                                        .monospacedDigit()
                                        .textSelection(.enabled)
                                    Text("Caduca en \(left / 60):\(String(format: "%02d", left % 60))")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .monospacedDigit()
                                }
                                .padding(.vertical, 4)
                            } else {
                                Text("El código ha caducado. Pide otro.")
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    Button(pairing == nil ? "Obtener código de vinculación" : "Obtener otro código") {
                        Task { pairing = await connection.newPairingCode() }
                    }
                    .disabled(connection.isWorking)
                } header: {
                    Text("Vincular una IA")
                } footer: {
                    Text("En la IA, añade un conector personalizado con esta dirección. Al conectarlo te pedirá un código: pulsa «Obtener código de vinculación» y escríbelo. Vale 5 minutos y una sola vez.")
                }

                Section {
                    if connection.tokens.isEmpty {
                        Text("Ninguna IA conectada todavía.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(connection.tokens) { token in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(token.name)
                            Group {
                                let role = token.allowsWrite ? "lectura y escritura" : "solo lectura"
                                if let used = token.lastUsed {
                                    Text("\(token.kind == "personal" ? "Token" : "Vinculada") · \(role) · usada \(used, format: .relative(presentation: .named))")
                                } else {
                                    Text("\(token.kind == "personal" ? "Token" : "Vinculada") · \(role) · sin usar todavía")
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                        .swipeActions {
                            Button("Desconectar", role: .destructive) {
                                Task { await connection.revoke(token) }
                            }
                        }
                        .contextMenu {
                            Button("Desconectar", systemImage: "xmark.circle", role: .destructive) {
                                Task { await connection.revoke(token) }
                            }
                        }
                    }
                } header: {
                    Text("Conectadas")
                } footer: {
                    Text("Desliza (o haz clic secundario) para desconectar una IA.")
                }

                Section {
                    Button("Crear token personal") {
                        tokenName = ""
                        isNamingToken = true
                    }
                    .disabled(connection.isWorking)
                    if let newToken {
                        copyRow(title: newToken.name, value: newToken.token)
                    }
                } header: {
                    Text("Avanzado")
                } footer: {
                    Text(newToken == nil
                         ? "Para herramientas que no saben iniciar sesión: usan este token como «Authorization: Bearer». Respeta el ajuste de «Permitir cambios»."
                         : "Cópialo ahora: no se vuelve a mostrar.")
                }

                if let last = connection.lastPublished {
                    Section {
                        LabeledContent("Última actualización") {
                            Text(last, format: .relative(presentation: .named))
                        }
                        Button("Actualizar ahora") {
                            Task { await connection.publishNow() }
                        }
                        .disabled(connection.isWorking)
                    }
                }
            }

            if let error = connection.error {
                Section {
                    Text(error)
                        .foregroundStyle(.red)
                }
            }
        }
        .navigationTitle("Conectar con IA")
        .task { await connection.loadTokens() }
        .refreshable { await connection.loadTokens() }
        .confirmationDialog("¿Desconectar Grade de las IAs?", isPresented: $isConfirmingOff, titleVisibility: .visible) {
            Button("Desactivar y borrar la copia", role: .destructive) {
                pairing = nil
                newToken = nil
                Task { await connection.disable() }
            }
        } message: {
            Text("Se borra la copia del servidor y se desconectan todas las IAs, en todos tus dispositivos.")
        }
        .alert("Nombre del token", isPresented: $isNamingToken) {
            TextField("Por ejemplo, Brain", text: $tokenName)
            Button("Crear") {
                Task { newToken = await connection.createToken(name: tokenName) }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }

    private func copyRow(title: String, value: String) -> some View {
        Button {
            #if os(iOS)
            UIPasteboard.general.string = value
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            #endif
            copied = value
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .foregroundStyle(.primary)
                Text(value)
                    .font(.footnote.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(copied == value ? "Copiado" : "Toca para copiar")
                    .font(.caption)
                    .foregroundStyle(.tint)
            }
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
    }

    private static func formatted(_ code: String) -> String {
        if code.count == 8 { return "\(code.prefix(4)) \(code.suffix(4))" }
        if code.count == 6 { return "\(code.prefix(3)) \(code.suffix(3))" }
        return code
    }
}
