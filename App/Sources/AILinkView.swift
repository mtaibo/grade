import SwiftUI

/// An AI waiting on its web page to be let in: who it is, what it may do, and the number on that
/// page, which only someone looking at it can know.
struct AILinkView: View {
    let link: AIConnection.IncomingLink

    private enum Phase: Equatable {
        case loading
        case asking(AIConnection.LinkDetails)
        case connected(String)
        case ended(title: String, message: String)
    }

    @Environment(AIConnection.self) private var connection
    @Environment(\.dismiss) private var dismiss
    @State private var phase = Phase.loading
    @State private var canWrite = false
    @State private var error: String?
    @State private var isAnswering = false

    var body: some View {
        NavigationStack {
            ScrollView {
                content
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 24)
            }
            .scrollBounceBehavior(.basedOnSize)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    CloseToolbarButton {
                        if case .asking = phase { Task { await connection.refuse(link) } }
                        dismiss()
                    }
                    .disabled(isAnswering)
                }
            }
        }
        .presentationDetents([.large])
        .interactiveDismissDisabled()
        .macSheetSize(width: 440, height: 560)
        .task(id: link.id) { await load() }
        .sensoryFeedback(trigger: phase) { _, new in
            switch new {
            case .connected: .success
            case .ended: .error
            default: nil
            }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .loading:
            if let error {
                message("No se ha podido abrir", error, symbol: "wifi.exclamationmark", color: .secondary)
                wideButton("Reintentar") { Task { await load() } }
            } else {
                ProgressView()
                    .padding(.top, 120)
            }
        case .asking(let details):
            asking(details)
        case .connected(let name):
            message("Conectado con \(name)", "Vuelve a la página: terminará sola en un momento.", symbol: "checkmark.circle.fill", color: .green)
            wideButton("Listo") { dismiss() }
        case .ended(let title, let text):
            message(title, text, symbol: "xmark.circle.fill", color: .secondary)
            wideButton("Cerrar") { dismiss() }
        }
    }

    private func asking(_ details: AIConnection.LinkDetails) -> some View {
        VStack(spacing: 24) {
            VStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .font(.system(size: 40))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text("¿Conectar \(details.clientName)?")
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .accessibilityAddTraits(.isHeader)
                Text("Lo pide \(details.destination). Sigue solo si acabas de pedirlo tú.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }

            VStack(spacing: 8) {
                AIPermissionPicker(canWrite: $canWrite)
                Text(AIPermissionPicker.explanation(canWrite))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(spacing: 12) {
                Text("Toca el número que ves en la página")
                    .font(.headline)
                HStack(spacing: 12) {
                    ForEach(details.choices, id: \.self) { number in
                        Button {
                            answer(number, details)
                        } label: {
                            Text(String(number))
                                .font(.system(.title, design: .rounded, weight: .bold))
                                .monospacedDigit()
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.glass)
                    }
                }
                .disabled(isAnswering)
                .overlay { if isAnswering { ProgressView() } }
                if let error {
                    Text(error)
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            if !connection.isEnabled {
                VStack(spacing: 6) {
                    Text("Al conectarla se activa Conectar con IA. \(AIConsent.text)")
                    Link("Política de privacidad", destination: AccountView.privacyPolicy)
                        .foregroundStyle(.tint)
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.top, 8)
    }

    private func message(_ title: String, _ text: String, symbol: String, color: Color) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 56))
                .foregroundStyle(color)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(.title2, design: .rounded, weight: .bold))
            Text(text)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .padding(.top, 72)
        .padding(.bottom, 32)
    }

    private func wideButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(.glassProminent)
    }

    private func load() async {
        error = nil
        phase = .loading
        do {
            if let details = try await connection.details(of: link) {
                phase = .asking(details)
            } else {
                phase = Self.gone
            }
        } catch {
            guard !Task.isCancelled else { return }
            self.error = AIConnection.describe(error)
        }
    }

    private func answer(_ number: Int, _ details: AIConnection.LinkDetails) {
        isAnswering = true
        error = nil
        Task {
            switch await connection.approve(link, number: number, canWrite: canWrite) {
            case .connected:
                phase = .connected(details.clientName)
                await connection.loadTokens()
            case .wrongNumber:
                phase = .ended(title: "Ese no era el número", message: "Por seguridad no se ha conectado. Vuelve a empezar desde la página.")
            case .gone:
                phase = Self.gone
            case .failed(let text):
                error = text
            }
            isAnswering = false
        }
    }

    private static let gone = Phase.ended(title: "La solicitud ha caducado", message: "Vuelve a la página y empieza otra vez.")
}
