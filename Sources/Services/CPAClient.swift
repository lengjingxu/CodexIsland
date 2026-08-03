import Foundation

public final class CPAClient {
    public static let shared = CPAClient()

    private var baseURLs: [String] = ["http://your-cpa-server.com"]
    private var managementKey: String = ""
    public private(set) var currentPollingInterval: TimeInterval = 300.0
    private var timer: Timer?

    public var currentBaseURL: String {
        baseURLs.first ?? "http://your-cpa-server.com"
    }

    public var currentManagementKey: String {
        managementKey
    }

    private init() {
        loadLocalConfig()
    }

    public func loadLocalConfig() {
        let envPath = NSString(string: "~/.config/codex-island/cpa.env").expandingTildeInPath
        if let content = try? String(contentsOfFile: envPath, encoding: .utf8) {
            for line in content.components(separatedBy: .newlines) {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                if trimmed.hasPrefix("CPA_BASE_URL=") {
                    let url = String(trimmed.dropFirst("CPA_BASE_URL=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"'/"))
                    if !url.isEmpty {
                        self.baseURLs.removeAll { $0 == url }
                        self.baseURLs.insert(url, at: 0)
                    }
                } else if trimmed.hasPrefix("CPA_MANAGEMENT_KEY=") {
                    self.managementKey = String(trimmed.dropFirst("CPA_MANAGEMENT_KEY=".count)).trimmingCharacters(in: CharacterSet(charactersIn: "\"\'"))
                }
            }
        }
    }

    public func updateConfig(url: String, key: String, interval: TimeInterval = 300.0) {
        var cleanUrl = url.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleanUrl.hasPrefix("http://") && !cleanUrl.hasPrefix("https://") {
            cleanUrl = "http://" + cleanUrl
        }
        while cleanUrl.hasSuffix("/") {
            cleanUrl.removeLast()
        }

        self.baseURLs = [cleanUrl]
        self.managementKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.currentPollingInterval = interval

        saveToEnvFile(url: cleanUrl, key: self.managementKey)
        startPolling(interval: interval)
    }

    private func saveToEnvFile(url: String, key: String) {
        let dir = NSString(string: "~/.config/codex-island").expandingTildeInPath
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let envPath = (dir as NSString).appendingPathComponent("cpa.env")
        let content = "CPA_BASE_URL=\"\(url)\"\nCPA_MANAGEMENT_KEY=\"\(key)\"\n"
        try? content.write(toFile: envPath, atomically: true, encoding: .utf8)
    }

    public func startPolling(interval: TimeInterval = 300.0) {
        self.currentPollingInterval = interval
        timer?.invalidate()
        fetchData()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            self?.fetchData()
        }
    }

    public func stopPolling() {
        timer?.invalidate()
        timer = nil
    }

    public func fetchData() {
        let host = baseURLs[0]
        guard let url = URL(string: "\(host)/v0/management/auth-files") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5.0
        if !managementKey.isEmpty {
            request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        }

        URLSession.shared.dataTask(with: request) { data, response, error in
            guard let data = data, error == nil,
                  let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                Task { @MainActor in
                    SessionStateStore.shared.isCPAOnline = false
                }
                return
            }

            let parsedAccounts = self.parseAccountsData(data)
            
            // 找到主活跃 Codex 账号
            if let activeCodexRaw = self.findActiveCodexAccount(data) {
                let authIndex = activeCodexRaw.authIndex
                let accountId = activeCodexRaw.accountId
                
                // 发起 /v0/management/api-call 代理请求获取 wham/usage
                self.fetchWhamUsage(host: host, authIndex: authIndex, accountId: accountId) { whamData in
                    self.fetchCPAUserApiKeys(host: host) { users in
                        Task { @MainActor in
                            SessionStateStore.shared.isCPAOnline = true
                            SessionStateStore.shared.updateCPAStats(accounts: parsedAccounts, users: users, whamUsage: whamData)
                        }
                    }
                }
            } else {
                self.fetchCPAUserApiKeys(host: host) { users in
                    Task { @MainActor in
                        SessionStateStore.shared.isCPAOnline = true
                        SessionStateStore.shared.updateCPAStats(accounts: parsedAccounts, users: users, whamUsage: nil)
                    }
                }
            }
        }.resume()
    }

    private struct CodexRawAuth {
        let authIndex: String
        let accountId: String
    }

    private func findActiveCodexAccount(_ data: Data) -> CodexRawAuth? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["files"] as? [[String: Any]] ?? json["auth_files"] as? [[String: Any]] else {
            return nil
        }

        for item in list {
            let provider = item["provider"] as? String ?? item["type"] as? String ?? ""
            let status = item["status"] as? String ?? ""
            let disabled = item["disabled"] as? Bool ?? false
            if provider == "codex" && (status == "active" || !disabled) {
                let authIndex = item["auth_index"] as? String ?? ""
                let idToken = item["id_token"] as? [String: Any] ?? [:]
                let accountId = idToken["chatgpt_account_id"] as? String ?? ""
                if !authIndex.isEmpty {
                    return CodexRawAuth(authIndex: authIndex, accountId: accountId)
                }
            }
        }
        return nil
    }

    private func fetchWhamUsage(host: String, authIndex: String, accountId: String, completion: @escaping ([String: Any]?) -> Void) {
        guard let url = URL(string: "\(host)/v0/management/api-call") else {
            completion(nil)
            return
        }

        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 8.0
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if !managementKey.isEmpty {
            req.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        }

        var headerMap: [String: String] = [
            "Authorization": "Bearer $TOKEN$",
            "Content-Type": "application/json",
            "User-Agent": "codex_cli_rs/0.76.0 (Debian 13.0.0; x86_64) WindowsTerminal"
        ]
        if !accountId.isEmpty {
            headerMap["Chatgpt-Account-Id"] = accountId
        }

        let bodyDict: [String: Any] = [
            "authIndex": authIndex,
            "method": "GET",
            "url": "https://chatgpt.com/backend-api/wham/usage",
            "header": headerMap
        ]

        req.httpBody = try? JSONSerialization.data(withJSONObject: bodyDict)

        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let bodyStr = json["body"] as? String,
                  let bodyData = bodyStr.data(using: .utf8),
                  let usageJson = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else {
                completion(nil)
                return
            }

            completion(usageJson)
        }.resume()
    }

    private func fetchCPAUserApiKeys(host: String, completion: @escaping ([UserUsageItem]) -> Void) {
        guard let url = URL(string: "\(host)/v0/management/api-keys") else {
            completion([])
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 5.0
        if !managementKey.isEmpty {
            request.setValue("Bearer \(managementKey)", forHTTPHeaderField: "Authorization")
        }

        URLSession.shared.dataTask(with: request) { data, _, _ in
            guard let data = data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let keysList = json["api-keys"] as? [Any] else {
                completion([])
                return
            }

            var items: [UserUsageItem] = []
            for item in keysList {
                let keyStr: String
                if let str = item as? String {
                    keyStr = str
                } else if let dict = item as? [String: Any], let k = dict["api-key"] as? String ?? dict["key"] as? String {
                    keyStr = k
                } else {
                    continue
                }

                let maskedKey = keyStr.count > 12 ? "\(keyStr.prefix(8))...\(keyStr.suffix(3))" : keyStr
                items.append(UserUsageItem(apiKey: maskedKey, successCount: 0, failedCount: 0, totalTokens: 0))
            }

            completion(items)
        }.resume()
    }

    private func parseAccountsData(_ data: Data) -> [CPAAccountQuota] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["files"] as? [[String: Any]] ?? json["auth_files"] as? [[String: Any]] else {
            return []
        }

        return list.compactMap { item -> CPAAccountQuota? in
            let name = item["name"] as? String ?? item["id"] as? String ?? "unknown"
            let provider = item["provider"] as? String ?? item["type"] as? String ?? "codex"
            let status = item["status"] as? String ?? "active"
            let cooldownUntil = item["cooldown_until"] as? String
            let success = item["success"] as? Int ?? 0
            let failed = item["failed"] as? Int ?? 0

            let idToken = item["id_token"] as? [String: Any] ?? [:]
            let planType = idToken["plan_type"] as? String ?? "Pro"
            let subUntil = idToken["chatgpt_subscription_active_until"] as? String

            let meta = item["metadata"] as? [String: Any] ?? [:]
            let quotaRemaining = meta["quota_remaining_percentage"] as? Double ?? 100.0

            return CPAAccountQuota(
                name: name,
                provider: provider,
                status: status,
                planType: planType,
                subscriptionUntil: subUntil,
                cooldownUntil: cooldownUntil,
                quotaRemainingPercent: quotaRemaining,
                successCount: success,
                failedCount: failed,
                reset5hTimestamp: nil
            )
        }
    }
}
