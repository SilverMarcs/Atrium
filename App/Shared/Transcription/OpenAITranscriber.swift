import Foundation

/// Turns a recorded M4A file into plain text. Recording and draft insertion
/// remain independent of the provider and its credentials.
actor OpenAITranscriber {
    let apiKey: String
    let model = "gpt-transcribe"

    init(apiKey: String) {
        self.apiKey = apiKey
    }

    func transcribe(audio bytes: Data) async throws -> String {
        guard bytes.count < 25_000_000 else {
            throw NSError(domain: "Transcription", code: 1, userInfo: [NSLocalizedDescriptionKey: "This recording is too large. Try a shorter recording."])
        }
        let boundary = UUID().uuidString
        var body = Data()
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"model\"\r\n\r\n\(model)\r\n".utf8))
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"dictation.m4a\"\r\nContent-Type: audio/mp4\r\n\r\n".utf8))
        body.append(bytes)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        guard let url = URL(string: "https://api.openai.com/v1/audio/transcriptions") else { throw URLError(.badURL) }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        // Give a brief connection drop or server outage one silent retry.
        do {
            return try await upload(request, body: body)
        } catch let error as URLError where [.networkConnectionLost, .timedOut, .badServerResponse].contains(error.code) {
            try await Task.sleep(for: .seconds(1))
            return try await upload(request, body: body)
        }
    }

    private func upload(_ request: URLRequest, body: Data) async throws -> String {
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        guard let response = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (500...599).contains(response.statusCode) { throw URLError(.badServerResponse) }
        guard (200..<300).contains(response.statusCode) else {
            // Keep diagnostics useful without exposing keys or recorded content.
            let requestID = response.value(forHTTPHeaderField: "x-request-id") ?? "unavailable"
            throw NSError(domain: "OpenAITranscription", code: response.statusCode, userInfo: [NSLocalizedDescriptionKey: "OpenAI transcription failed (HTTP \(response.statusCode), request \(requestID)). Check your API key, billing, and connection."])
        }
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        guard let text = object?["text"] as? String else { throw URLError(.cannotParseResponse) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
