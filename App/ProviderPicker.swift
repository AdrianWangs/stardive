import SwiftUI

struct ProviderEndpoint: Identifiable {
    let id: String
    let name: String
    let tier: String
    let rates: String

    var displayRates: String {
        let parts = rates.components(separatedBy: "  /  ")
        guard parts.count == 2 else { return rates }
        let input = L10n.displayPrice(parts[0].replacingOccurrences(of: " in", with: ""))
        let output = L10n.displayPrice(parts[1].replacingOccurrences(of: " out", with: ""))
        return "输入 \(input) · 输出 \(output)"
    }

    static func decode(_ data: Data) throws -> [ProviderEndpoint] {
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let model = json?["data"] as? [String: Any],
              let rows = model["endpoints"] as? [[String: Any]] else { throw URLError(.cannotParseResponse) }
        var seen = Set<String>()
        let endpoints: [ProviderEndpoint] = rows.compactMap { row in
            guard let tag = row["tag"] as? String, !tag.isEmpty, seen.insert(tag).inserted,
                  let name = row["provider_name"] as? String else { return nil }
            let prices = row["pricing"] as? [String: Any]
            let input = CatalogModel.price(prices?["prompt"] as? String)
            let output = CatalogModel.price(prices?["completion"] as? String)
            let tier = row["service_tier"] as? String ?? "default"
            return ProviderEndpoint(id: tag, name: name, tier: tier,
                                    rates: "\(input) in  /  \(output) out")
        }
        return endpoints.sorted { $0.id < $1.id }
    }

    static func fetch(for model: String) async throws -> [ProviderEndpoint] {
        let url = URL(string: "https://openrouter.ai/api/v1/models")!
            .appending(path: model).appending(path: "endpoints")
        let (data, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 12))
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try decode(data)
    }
}

struct ProviderPicker: View {
    let catalog: ActionCatalog
    let choice: ActionChoice
    var namespace: String = ""
    @Environment(\.dismiss) private var dismiss
    @State private var endpoints: [ProviderEndpoint] = []
    @State private var loading = true
    @State private var query = ""

    var body: some View {
        List {
            Section {
                option(nil, title: "使用路由偏好", detail: catalog.routing.title)
            } footer: {
                Text("指定服务商将覆盖该模型的路由偏好；若不可用则不会自动切换其他节点。价格单位为美元 / 百万 Token。")
            }
            if loading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在加载服务商…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if endpoints.isEmpty {
                Button {
                    Task { await load() }
                } label: {
                    Label("服务商列表加载失败，点击重试", systemImage: "arrow.clockwise")
                }
            } else {
                Section(catalog.model(choice.primaryID).name) {
                    ForEach(endpoints.filter(matches)) { endpoint in
                        option(endpoint.id, title: endpoint.name, detail: "\(endpoint.id) · \(endpoint.displayRates)",
                               tier: endpoint.tier)
                    }
                }
            }
        }
        .navigationTitle("服务商")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, prompt: "搜索服务商或通道等级")
        .task { await load() }
    }

    private func matches(_ endpoint: ProviderEndpoint) -> Bool {
        query.isEmpty || "\(endpoint.name) \(endpoint.id) \(endpoint.tier)".localizedCaseInsensitiveContains(query)
    }

    private func option(_ tag: String?, title: String, detail: String, tier: String = "default") -> some View {
        Button {
            catalog.setProvider(tag, for: choice, namespace: namespace)
            dismiss()
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(title)
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        if tier != "default" {
                            Text(L10n.displayTier(tier))
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.orange)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(.orange.opacity(0.14), in: Capsule())
                        }
                    }
                    Text(detail)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer(minLength: 8)
                if tag == catalog.provider(for: choice, namespace: namespace) {
                    Image(systemName: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                }
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("provider-route-\(tag ?? "auto")")
    }

    private func load() async {
        loading = true
        defer { loading = false }
        endpoints = (try? await ProviderEndpoint.fetch(for: choice.primaryID)) ?? []
    }
}
