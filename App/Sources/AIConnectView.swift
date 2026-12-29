import SwiftUI

/// Cuenta → Conectar con IA: what it is and a button to turn it on; then the AIs connected, what
/// they've changed, and how to connect another.
struct AIConnectView: View {
    @Environment(AIConnection.self) private var connection

    var body: some View {
        Group {
            if connection.isEnabled {
                AIConnectionsList()
            } else {
                AIIntroduction()
            }
        }
        .navigationTitle("Conectar con IA")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// What the user agrees to when turning it on, here or from an AI's page.
enum AIConsent {
    static let text = "Grade guardará en su servidor una copia de tus asignaturas, notas, anotaciones, fechas y expediente, y la mantendrá al día. Solo la leen las IAs que conectes, y cada una trata esos datos según sus condiciones. Las guías docentes no se incluyen."
}

// MARK: - Off

private struct AIIntroduction: View {
    @Environment(AIConnection.self) private var connection

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .font(.system(size: 46))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Tus notas, en tu IA")
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .accessibilityAddTraits(.isHeader)
                    Text("Conecta Claude, ChatGPT o la que uses, y háblale de tus asignaturas.")
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .listRowBackground(Color.clear)
            }

            Section {
                feature("Pregúntale", "«¿Qué necesito en el final de Álgebra para aprobar?»", symbol: "text.bubble")
                feature("Que lo apunte ella", "«He sacado un 7,5 en el control». Tú eliges si puede hacer cambios, y cada uno se puede deshacer.", symbol: "square.and.pencil")
                feature("Tú tienes el control", "Desconecta una IA cuando quieras. Al desactivarlo se borra la copia del servidor.", symbol: "hand.raised")
            }

            Section {
                Button {
                    Task { await connection.enable() }
                } label: {
                    ZStack {
                        Text("Activar").opacity(connection.isWorking ? 0 : 1)
                        if connection.isWorking { ProgressView().controlSize(.small) }
                    }
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .disabled(connection.isWorking)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = connection.error {
                        Text(error).foregroundStyle(.red)
                    }
                    Text(AIConsent.text)
                    Link("Política de privacidad", destination: AccountView.privacyPolicy)
                        .font(.footnote)
                }
                .padding(.top, 8)
            }
        }
    }

    private func feature(_ title: String, _ detail: String, symbol: String) -> some View {
        AccountRow(title: title, detail: detail, symbol: symbol)
            .padding(.vertical, 2)
    }
}

// MARK: - On

private struct AIConnectionsList: View {
    @Environment(AIConnection.self) private var connection
    @State private var isConfirmingOff = false

    private var linked: [AIConnection.Token] { connection.tokens.filter { !$0.isPersonal } }

    var body: some View {
        List {
            Section {
                ForEach(linked) { token in
                    NavigationLink {
                        AIPermissionView(tokenID: token.id)
                    } label: {
                        AccountRow(title: token.name, detail: token.summary, symbol: "sparkles")
                    }
                }
                NavigationLink {
                    AIGuideView()
                } label: {
                    Label {
                        Text(linked.isEmpty ? "Conectar una IA" : "Conectar otra IA")
                    } icon: {
                        Image(systemName: "plus.circle")
                            .foregroundStyle(.tint)
                            .macRowIcon()
                    }
                }
            } header: {
                Text("Tus IAs")
            } footer: {
                if linked.isEmpty, connection.hasLoadedTokens {
                    Text("Todavía no hay ninguna conectada. Se tarda un minuto.")
                }
            }

            Section {
                NavigationLink {
                    AIChangesView()
                } label: {
                    AccountRow(title: "Cambios", detail: changesDetail, symbol: "clock.arrow.circlepath")
                }
            } footer: {
                Text("Lo que pida una IA entra al abrir Grade, o en unos segundos si ya está abierta.")
            }

            Section {
                NavigationLink {
                    AIAdvancedView()
                } label: {
                    AccountRow(title: "Avanzado", detail: "Tokens y copia del servidor", symbol: "gearshape")
                }
            }

            Section {
                Button("Desactivar", role: .destructive) { isConfirmingOff = true }
                    .disabled(connection.isWorking)
                    .confirmationDialog("¿Desactivar Conectar con IA?", isPresented: $isConfirmingOff, titleVisibility: .visible) {
                        Button("Desactivar y borrar la copia", role: .destructive) {
                            Task { await connection.disable() }
                        }
                    } message: {
                        Text("Se borra la copia del servidor y se desconectan todas las IAs, en todos tus dispositivos. Tus notas en Grade no cambian.")
                    }
            } footer: {
                if let error = connection.error {
                    Text(error).foregroundStyle(.red)
                }
            }
        }
        // One just approved shows up once its page finishes, a few seconds later.
        .task {
            while !Task.isCancelled {
                await connection.loadTokens()
                try? await Task.sleep(for: .seconds(5))
            }
        }
        .refreshable { await connection.loadTokens() }
    }

    private var changesDetail: String {
        guard let last = connection.changes.log.first else { return "Aún no ha cambiado nada" }
        return last.summary
    }
}

extension AIConnection.Token {
    var permission: String { allowsWrite ? "Leer y cambiar" : "Solo leer" }

    var summary: String {
        guard let lastUsed else { return "\(permission) · sin usar todavía" }
        return "\(permission) · usada \(lastUsed.formatted(.relative(presentation: .named)))"
    }
}

/// «Solo leer» or «Leer y cambiar», the same wherever it's chosen.
struct AIPermissionPicker: View {
    @Binding var canWrite: Bool

    var body: some View {
        Picker("Permiso", selection: $canWrite) {
            Text("Solo leer").tag(false)
            Text("Leer y cambiar").tag(true)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    static func explanation(_ canWrite: Bool) -> String {
        canWrite
            ? "Podrá apuntar notas y fechas, añadir asignaturas y cambiar cómo se evalúan. Todo queda en Cambios y se puede deshacer."
            : "Verá tus asignaturas, notas, fechas y expediente, sin poder cambiar nada."
    }
}

/// One connection: what it may do, and disconnecting it.
private struct AIPermissionView: View {
    let tokenID: String
    @Environment(AIConnection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @State private var isConfirming = false

    var body: some View {
        List {
            if let token = connection.tokens.first(where: { $0.id == tokenID }) {
                Section {
                    AIPermissionPicker(canWrite: Binding(
                        get: { token.allowsWrite },
                        set: { allows in Task { await connection.setAllowsWrite(allows, for: token) } }
                    ))
                    .disabled(connection.isWorking)
                } header: {
                    Text("Permiso")
                } footer: {
                    Text(AIPermissionPicker.explanation(token.allowsWrite) + (token.allowsWrite ? " Si la IA dice que no puede, empieza un chat nuevo." : ""))
                }

                Section {
                    LabeledContent("Conectada", value: token.created.formatted(date: .abbreviated, time: .omitted))
                    LabeledContent("Último uso", value: token.lastUsed?.formatted(.relative(presentation: .named)) ?? "Ninguno")
                }

                Section {
                    Button("Desconectar", role: .destructive) { isConfirming = true }
                        .confirmationDialog("¿Desconectar \(token.name)?", isPresented: $isConfirming, titleVisibility: .visible) {
                            Button("Desconectar", role: .destructive) {
                                Task {
                                    await connection.revoke(token)
                                    if connection.error == nil { dismiss() }
                                }
                            }
                        } message: {
                            Text("Dejará de ver tus datos al momento. Lo que ya haya cambiado se queda.")
                        }
                } footer: {
                    if let error = connection.error {
                        Text(error).foregroundStyle(.red)
                    }
                }
            } else if connection.hasLoadedTokens {
                Text("Ya no está conectada.")
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle(connection.tokens.first { $0.id == tokenID }?.name ?? "")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Changes

/// What AIs have changed, newest first, each one undoable.
private struct AIChangesView: View {
    @Environment(AIConnection.self) private var connection
    @State private var conflict: AIChanges.Applied?

    private var days: [(day: Date, changes: [AIChanges.Applied])] {
        Dictionary(grouping: connection.changes.log) { Calendar.current.startOfDay(for: $0.date) }
            .sorted { $0.key > $1.key }
            .map { ($0.key, $0.value) }
    }

    var body: some View {
        List {
            ForEach(days, id: \.day) { day in
                Section(Self.title(day.day)) {
                    ForEach(day.changes) { change in
                        row(change)
                    }
                }
            }
            if !days.isEmpty {
                Section {} footer: {
                    Text("Aquí salen los cambios que ha aplicado este dispositivo. Los que aplique otro se deshacen desde él.")
                }
            }
        }
        .overlay {
            if connection.changes.log.isEmpty {
                ContentUnavailableView(
                    "Sin cambios", systemImage: "clock.arrow.circlepath",
                    description: Text("Cuando una IA apunte una nota o cambie una fecha, lo verás aquí y podrás deshacerlo.")
                )
            }
        }
        .navigationTitle("Cambios")
        .navigationBarTitleDisplayMode(.inline)
        .task { await connection.checkForChanges() }
        .refreshable { await connection.checkForChanges() }
    }

    private static func title(_ day: Date) -> String {
        let text = day.formatted(.dateTime.weekday(.wide).day().month(.wide))
        return text.prefix(1).localizedUppercase + text.dropFirst()
    }

    private func row(_ change: AIChanges.Applied) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(change.summary)
                    .strikethrough(change.isUndone)
                    .foregroundStyle(change.isUndone ? .secondary : .primary)
                Text("\(change.clientName) · \(change.date.formatted(date: .omitted, time: .shortened))")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if change.isUndone {
                Text("Deshecho")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                Button("Deshacer") {
                    if connection.changes.losesLaterEdits(change) { conflict = change } else { undo(change) }
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Deshacer: \(change.summary)")
                // On the button, so it opens beside the change it's about.
                .confirmationDialog(
                    "Has editado esta asignatura después",
                    isPresented: Binding(get: { conflict?.id == change.id }, set: { if !$0 { conflict = nil } }),
                    titleVisibility: .visible
                ) {
                    Button("Deshacer de todos modos", role: .destructive) { undo(change) }
                } message: {
                    Text(change.addedSubject
                         ? "Se borrará la asignatura con todo lo que le has puesto desde entonces."
                         : "Volverá a como estaba antes de este cambio, sin lo que has editado desde entonces.")
                }
            }
        }
    }

    private func undo(_ change: AIChanges.Applied) {
        withAnimation { connection.changes.undo(change) }
    }
}

private extension AIChanges.Applied {
    var addedSubject: Bool {
        undo.contains { if case .removeRecord = $0 { true } else { false } }
    }
}

// MARK: - Advanced

/// Personal tokens, for tools that can't sign in, and the state of the copy on the server.
private struct AIAdvancedView: View {
    @Environment(AIConnection.self) private var connection
    @State private var isNaming = false
    @State private var name = ""
    @State private var newToken: AIConnection.NewToken?

    private var personal: [AIConnection.Token] { connection.tokens.filter(\.isPersonal) }

    var body: some View {
        List {
            Section {
                ForEach(personal) { token in
                    NavigationLink {
                        AIPermissionView(tokenID: token.id)
                    } label: {
                        AccountRow(title: token.name, detail: token.summary, symbol: "key")
                    }
                }
                Button("Crear un token") {
                    name = ""
                    isNaming = true
                }
                .disabled(connection.isWorking)
                if let newToken {
                    CopyRow(title: newToken.name, value: newToken.token)
                }
            } header: {
                Text("Tokens personales")
            } footer: {
                Text(newToken == nil
                     ? "Para programas que no saben iniciar sesión. Se envía como «Authorization: Bearer». Empiezan pudiendo solo leer: toca uno para cambiarlo."
                     : "Cópialo ahora: no se vuelve a mostrar. Quien lo tenga puede ver tus notas.")
            }

            Section {
                CopyRow(title: "Dirección del servidor", value: AIConnection.mcpURL.absoluteString)
                if let last = connection.lastPublished {
                    LabeledContent("Copia actualizada", value: last.formatted(.relative(presentation: .named)))
                }
                Button("Actualizar ahora") {
                    Task { await connection.publishNow() }
                }
                .disabled(connection.isWorking)
            } header: {
                Text("Servidor")
            } footer: {
                if let error = connection.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("Se actualiza sola unos segundos después de cada cambio.")
                }
            }
        }
        .navigationTitle("Avanzado")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Nombre del token", isPresented: $isNaming) {
            TextField("Mi programa", text: $name)
            Button("Crear") {
                Task { newToken = await connection.createToken(name: name.trimmingCharacters(in: .whitespaces)) }
            }
            Button("Cancelar", role: .cancel) {}
        }
    }
}

/// A value to take elsewhere: tapping it copies it.
struct CopyRow: View {
    let title: String
    let value: String
    @State private var copies = 0
    @State private var isCopied = false

    var body: some View {
        Button {
            #if os(iOS)
            UIPasteboard.general.string = value
            #else
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            #endif
            copies += 1
            isCopied = true
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(Color.primary)
                    Text(value)
                        .font(.footnote.monospaced())
                        .foregroundStyle(Color.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: isCopied ? "checkmark" : "document.on.document")
                    .foregroundStyle(.tint)
                    .contentTransition(.symbolEffect(.replace))
            }
            .contentShape(.rect)
        }
        #if os(macOS)
        .buttonStyle(.plain)
        #endif
        .sensoryFeedback(.success, trigger: copies)
        .accessibilityLabel("Copiar \(title)")
        .accessibilityValue(isCopied ? "Copiado" : value)
        .task(id: copies) {
            guard copies > 0 else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { isCopied = false }
        }
    }
}
