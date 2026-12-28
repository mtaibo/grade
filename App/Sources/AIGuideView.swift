import SwiftUI

/// How to connect each AI, step by step: they all end on a page with a number to tap in Grade.
struct AIGuideView: View {
    enum Client: String, CaseIterable, Identifiable {
        case claude = "Claude", chatGPT = "ChatGPT", other = "Otra"

        var id: Self { self }

        var link: (title: String, url: URL)? {
            switch self {
            case .claude: ("Abrir los conectores de Claude", URL(string: "https://claude.ai/customize/connectors")!)
            case .chatGPT: ("Abrir los plugins de ChatGPT", URL(string: "https://chatgpt.com/plugins")!)
            case .other: nil
            }
        }

        /// What to do between copying the address and answering in Grade.
        var steps: [String] {
            switch self {
            case .claude: ["En claude.ai, abre Conectores y añade un conector personalizado.", "Ponle de nombre Grade, pega la dirección y conéctalo."]
            case .chatGPT: ["En chatgpt.com, abre Plugins, pulsa + y elige «Add custom MCP server».", "Ponle de nombre Grade, pega la dirección y créalo."]
            case .other: ["Busca dónde añadir un conector o servidor MCP remoto.", "Pega la dirección y conéctalo."]
            }
        }

        var note: String {
            switch self {
            case .claude: "Lo más cómodo es hacerlo en un ordenador. Después lo tendrás también en la app de Claude del móvil. El plan gratuito permite un conector personalizado."
            case .chatGPT: "Solo se puede añadir desde la web, y no todos los planes lo permiten."
            case .other: "Sirve cualquier programa compatible con MCP por internet."
            }
        }
    }

    @State private var client = Client.claude

    var body: some View {
        List {
            Section {
                Picker("IA", selection: $client) {
                    ForEach(Client.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
            }

            Section {
                step(1, "Copia la dirección de Grade.")
                CopyRow(title: "Dirección", value: AIConnection.mcpURL.absoluteString)
                ShareLink(item: AIConnection.mcpURL) {
                    Label("Enviarla a otro dispositivo", systemImage: "square.and.arrow.up")
                }
                ForEach(Array(client.steps.enumerated()), id: \.element) { index, text in
                    step(index + 2, text)
                }
                if let link = client.link {
                    Link(destination: link.url) {
                        Label(link.title, systemImage: "arrow.up.right.square")
                    }
                }
                step(client.steps.count + 2, "Se abrirá una página con un código QR o un botón. Ábrela en Grade y toca el número que te enseñe.")
            } footer: {
                Text(client.note)
            }

            Section {
                NavigationLink("Usar un código") { AIPairingCodeView() }
            } footer: {
                Text("Si no puedes abrir Grade desde la página, escribe en ella un código.")
            }
        }
        .navigationTitle("Conectar una IA")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: "\(number).circle.fill")
                .foregroundStyle(.tint)
                .macRowIcon()
        }
    }
}

/// A code to type on the AI's page instead of opening Grade from it.
private struct AIPairingCodeView: View {
    @Environment(AIConnection.self) private var connection
    @State private var canWrite = false
    @State private var pairing: AIConnection.PairingCode?

    var body: some View {
        List {
            Section {
                AIPermissionPicker(canWrite: $canWrite)
            } header: {
                Text("Permiso")
            } footer: {
                Text(AIPermissionPicker.explanation(canWrite))
            }

            Section {
                if let pairing {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let left = Int(pairing.expiresAt.timeIntervalSince(context.date))
                        VStack(spacing: 6) {
                            Text(Self.formatted(pairing.code))
                                .font(.system(size: 38, weight: .bold, design: .rounded))
                                .minimumScaleFactor(0.6)
                                .lineLimit(1)
                                .textSelection(.enabled)
                                .foregroundStyle(left > 0 ? .primary : .tertiary)
                                .accessibilityLabel(pairing.code.map(String.init).joined(separator: " "))
                            Text(left > 0 ? "Caduca en \(Duration.seconds(left).formatted(.time(pattern: .minuteSecond)))" : "Ha caducado")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .monospacedDigit()
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 6)
                    }
                }
                Button(pairing == nil ? "Obtener un código" : "Obtener otro") {
                    Task { pairing = await connection.newPairingCode(canWrite: canWrite) }
                }
                .disabled(connection.isWorking)
            } footer: {
                if let error = connection.error {
                    Text(error).foregroundStyle(.red)
                } else {
                    Text("En la página de la IA, abre «Usar un código» y escríbelo. Vale una sola vez.")
                }
            }
        }
        // The code carries the permission it was made with.
        .onChange(of: canWrite) { pairing = nil }
        .navigationTitle("Usar un código")
        .navigationBarTitleDisplayMode(.inline)
    }

    private static func formatted(_ code: String) -> String {
        code.count == 8 ? "\(code.prefix(4))-\(code.suffix(4))" : code
    }
}
