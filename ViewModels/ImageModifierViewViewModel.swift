import Foundation
import Combine
import UIKit

class LLMImageChatViewViewModel: ObservableObject {
//    @Published var imageResponses: [UIImage] = []
    @Published var messages: [ChatMessage] = []
    @Published var isLoading: Bool = false
    @Published var errorMessage: String?
    
    private var dummyImageIndex = 0
    private let dummyImageNames = ["image1", "image2", "image3"]

    func generateImage(prompt: String) async {
        guard !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }

        await MainActor.run {
            isLoading = true
            errorMessage = nil
        }
        
        try? await Task.sleep(nanoseconds: 1_000_000_000) // simulate 1 sec loading
        
        await MainActor.run {
            let name = dummyImageNames[dummyImageIndex]
            print("🧪 Trying to load image named: \(name)")
            if let image = UIImage(named: name) {
                let message = ChatMessage(prompt: prompt, image: image)
                messages.append(message)
                dummyImageIndex += 1
            } else {
                errorMessage = "Image not found: \(name)"
            }
                    isLoading = false
                }
    }
}

struct LLMImageService {
    static func sendPrompt(_ promptText: String) async throws -> UIImage {
        guard let url = URL(string: "https://your-llm-api.com/generate-image") else {
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = ["prompt": promptText]
        request.httpBody = try JSONSerialization.data(withJSONObject: payload)

        let (data, _) = try await URLSession.shared.data(for: request)

        guard let responseDict = try JSONSerialization.jsonObject(with: data) as? [String: String],
              let base64Image = responseDict["image_base64"],
              let imageData = Data(base64Encoded: base64Image),
              let image = UIImage(data: imageData) else {
            throw NSError(domain: "InvalidImageResponse", code: 1, userInfo: nil)
        }

        return image
    }
}


