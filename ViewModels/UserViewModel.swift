//
//  UserViewViewModel.swift
//  photoer
//
//  Created by 刘骐铭 on 10/2/25.
//

import Foundation
import SwiftUI
import Combine

// Codable Structs for Cognito API

// For the request body
struct CognitoAuthRequest: Codable {
    let AuthFlow: String
    let ClientId: String
    let AuthParameters: AuthParameters
}

struct AuthParameters: Codable {
    let USERNAME: String
    let PASSWORD: String
}

// For the response body
struct CognitoAuthResponse: Codable {
    let AuthenticationResult: AuthenticationResult?
}

struct AuthenticationResult: Codable {
    let AccessToken: String
    let IdToken: String
    let RefreshToken: String
}

struct UploadRequestBody: Codable {
    let image_id: String
    let instruction: String
    let original: ImagePayload
    let mask: ImagePayload? // Mask is optional
}

struct ImagePayload: Codable {
    let filename: String
    let content_type: String
    let content_base64: String
}

// MARK: - Image Editing API Models

// Request Body for the Image Editing API
struct EditRequestBody: Codable {
    let image_id: String
    let model: String
    let options: EditOptions
    let instruction: String
    // For masked edits, you'd add a 'mask' field here, likely Base64 encoded.
    // We'll keep it simple for now as the API response indicates mask_used: false
    // let mask_data: String? // e.g., Base64 encoded mask image
//    let rect_x: CGFloat?dar
//    let rect_y: CGFloat?
//    let rect_width: CGFloat?
//    let rect_height: CGFloat?
}

struct EditOptions: Codable {
    let cfgScale: Int
    let seed: Int
}

// Response Body from the Image Editing API
struct EditResponseBody: Codable {
    let ok: Bool
    let summary: String? // The summary from the LLM
    let url: String?     // The URL of the edited image
    // You can add other fields from the response if you need them:
    // let bucket: String
    // let image_id: String
    // let step: Int
    // let edit_key: String
    // let edit_version: String
    // let manifest_key: String
    // let manifest_version: String
    // let mask_used: Bool
    // let mask_key: String
}

extension Data {
    enum ImageFormat {
        case jpeg, png, gif, unknown

        var fileExtension: String {
            switch self {
            case .jpeg: return "jpg"
            case .png: return "png"
            case .gif: return "gif"
            case .unknown: return "dat" // Default or unknown extension
            }
        }

        var mimeType: String {
            switch self {
            case .jpeg: return "image/jpeg"
            case .png: return "image/png"
            case .gif: return "image/gif"
            case .unknown: return "application/octet-stream" // Default MIME type
            }
        }
    }

    /// Tries to determine the image format by looking at the first few bytes (magic numbers).
    var imageFormat: ImageFormat {
        guard self.count >= 8 else { return .unknown } // Need at least a few bytes

        // Check for JPEG (FF D8 FF)
        if self[0] == 0xFF && self[1] == 0xD8 && self[2] == 0xFF {
            return .jpeg
        }
        // Check for PNG (89 50 4E 47 0D 0A 1A 0A)
        if self[0] == 0x89 && self[1] == 0x50 && self[2] == 0x4E && self[3] == 0x47 &&
           self[4] == 0x0D && self[5] == 0x0A && self[6] == 0x1A && self[7] == 0x0A {
            return .png
        }
        // Check for GIF (47 49 46 38)
        if self[0] == 0x47 && self[1] == 0x49 && self[2] == 0x46 && self[3] == 0x38 {
            return .gif
        }

        return .unknown // Return unknown if no match found
    }
}

@MainActor
class UserViewModel: ObservableObject {
    @Published var email = ""
    @Published var password = ""
    @Published var isLoggedIn = false
    @Published var isRegistered = false
    @Published var loginError: String?
    @Published var history: [String] = []
    @Published var savedImages: [UIImage] = []
    @Published var idToken: String? // ✅ ADD THIS LINE to store the token
    
    func login() {
        // Use a Task to run asynchronous code
                Task {
                    do {
                        // 1. Prepare the Request
                        let endpoint = URL(string: "https://cognito-idp.us-west-1.amazonaws.com/")!
                        var request = URLRequest(url: endpoint)
                        request.httpMethod = "POST"
                        
                        // 2. Set Headers
                        request.setValue("application/x-amz-json-1.1", forHTTPHeaderField: "Content-Type")
                        request.setValue("AWSCognitoIdentityProviderService.InitiateAuth", forHTTPHeaderField: "X-Amz-Target")

                        // 3. Create the Request Body
                        let authParams = AuthParameters(USERNAME: self.email, PASSWORD: self.password)
                        let authRequest = CognitoAuthRequest(
                            AuthFlow: "USER_PASSWORD_AUTH",
                            ClientId: "6hainrfpatgap4bjd2dlfi335u",
                            AuthParameters: authParams
                        )
                        request.httpBody = try JSONEncoder().encode(authRequest)
                        
                        // 4. Send the Request
                        let (data, response) = try await URLSession.shared.data(for: request)
                        
                        // 5. Handle the Response
                        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
                            // Handle server errors (e.g., incorrect credentials)
                            self.loginError = "Invalid email or password."
                            self.isLoggedIn = false
                            return
                        }
                        
                        let authResponse = try JSONDecoder().decode(CognitoAuthResponse.self, from: data)

                        // 6. Check for success and update state
                        if let result=authResponse.AuthenticationResult {
                            print("✅ Login successful!")
                            self.idToken = result.IdToken // ✅ SAVE THE TOKEN HERE
                            self.loginError = nil
                            self.isLoggedIn = true // This will trigger the view change in photoerApp.swift
                            print("ID Token: \(result.IdToken)")
                        } else {
                            self.loginError = "Authentication failed. Please try again."
                            self.isLoggedIn = false
                        }
                        
                    } catch {
                        // Handle network or decoding errors
                        print("❌ Login error: \(error)")
                        self.loginError = "An error occurred. Please check your connection."
                        self.isLoggedIn = false
                    }
                }
    }
    
    // Dummy logout function
    func logout() {
        isLoggedIn = false
        self.idToken = nil
        email = ""
        password = ""
        savedImages = [] // Clear images on logout
    }
    
    func addImageToDashboard(_ image: UIImage) {
            savedImages.append(image)
        }
    
    func deleteImage(_ image: UIImage) {
            if let index = savedImages.firstIndex(of: image) {
                savedImages.remove(at: index)
            }
        }
    
    func uploadPhoto(imageData: Data) async throws -> String? {
        guard let token = self.idToken else {
            print("❌ ERROR: No ID Token found before attempting upload.")
            throw URLError(.userAuthenticationRequired)
        }
        print("🔑 Using Token (truncated): \(String(token.prefix(10)))...\(String(token.suffix(10)))")

        let endpoint = URL(string: "https://t2phfjuqmg.execute-api.us-west-1.amazonaws.com/upload")!
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "Authorization")

        let base64Image = imageData.base64EncodedString() // Get the raw Base64 string
        
        let imageId = UUID().uuidString

        let imageFormatResult = imageData.imageFormat
        let contentType = imageFormatResult.mimeType
        let filename = "\(imageId).\(imageFormatResult.fileExtension)"

        // ❌ Lines adding the prefix have been removed.

        let originalPayload = ImagePayload(
            filename: filename,
            content_type: contentType,
            content_base64: base64Image // ✅ Send the raw Base64 string
        )

        let requestBody = UploadRequestBody(
            image_id: imageId,
            instruction: "Initial upload",
            original: originalPayload,
            mask: nil
        )

        do {
            request.httpBody = try JSONEncoder().encode(requestBody)
            if let bodyData = request.httpBody, let bodyString = String(data: bodyData, encoding: .utf8) {
            } else {
                print("⚠️ Could not encode or print request body.")
            }
        } catch {
            print("❌ ERROR encoding request body: \(error)")
            throw error
        }
        
        print("➡️ Attempting to upload photo. ID: \(imageId)")
        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            print("❌ ERROR: Did not receive a valid HTTP response.")
            throw URLError(.badServerResponse)
        }
        
        print("⬅️ Received Upload Response Status: \(httpResponse.statusCode)")
        print("--- Sending Upload Request ---")
        print("URL: \(request.url?.absoluteString ?? "N/A")")
        print("Method: \(request.httpMethod ?? "N/A")")
        print("Headers: \(request.allHTTPHeaderFields ?? [:])")
        if let bodyData = request.httpBody, let bodyString = String(data: bodyData, encoding: .utf8) {
            print("Body:\n\(bodyString)")
        } else {
            print("Body: (Not available or not UTF8)")
        }
        print("-----------------------------")
        if let responseString = String(data: data, encoding: .utf8) {
            print("⬅️ Received Upload Response Body:\n\(responseString)")
        } else {
            print("⚠️ Could not decode response body as UTF8 string.")
        }

        guard httpResponse.statusCode == 200 else {
            print("❌ ERROR: Upload failed with status code \(httpResponse.statusCode).")
            throw URLError(.badServerResponse, userInfo: [
                NSLocalizedDescriptionKey: "Server returned status \(httpResponse.statusCode)",
                "statusCode": httpResponse.statusCode,
                "responseBody": String(data: data, encoding: .utf8) ?? "N/A"
            ])
        }
        
        


        print("✅ Photo uploaded successfully with ID: \(imageId)")
        return imageId
    }
    
    
    func register(email: String, password: String) {
        // Placeholder for real registration logic
        self.email = email
        self.password = password
        isRegistered = true
    }
    

    func editPhoto(imageID: String, instruction: String, selectedRect: CGRect?) async throws -> (editedImage: UIImage, summary: String)? {
        guard let token = self.idToken else {
            print("❌ Auth token not available for image editing.")
            throw URLError(.userAuthenticationRequired)
        }
        print("🔑 Using Edit Token (truncated): \(String(token.prefix(10)))...\(String(token.suffix(10)))")

        // 1. Define your API Gateway endpoint for image editing
        // ⚠️ ENSURE THIS URL IS CORRECT AND DOESN'T CONTAIN INVALID CHARACTERS
        let endpointString = "https://t2phfjuqmg.execute-api.us-west-1.amazonaws.com/images/edit" // Example: Make sure this is your *actual* edit endpoint
        guard let endpoint = URL(string: endpointString) else {
            print("❌ ERROR: Invalid URL string for edit endpoint: \(endpointString)")
            throw URLError(.badURL) // Throw badURL error if the string is invalid
        }
        
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(token, forHTTPHeaderField: "Authorization")

        // 2. Prepare the request body
        let options = EditOptions(cfgScale: 9, seed: 42)
        
        let editRequestBody = EditRequestBody(
            image_id: imageID,
            model: "amazon.titan-image-generator-v2:0",
            options: options,
            instruction: instruction,
        )
        

        // Encode the struct into JSON data for the request body
        do {
            request.httpBody = try JSONEncoder().encode(editRequestBody)
        } catch {
            print("❌ ERROR encoding edit request body: \(error)")
            throw error
        }

        // --- Print Full Edit Request Details ---
        print("--- Sending Edit Request ---")
        print("URL: \(request.url?.absoluteString ?? "N/A")") // Crucial check for the URL
        print("Method: \(request.httpMethod ?? "N/A")")
        print("Headers: \(request.allHTTPHeaderFields ?? [:])")
        if let bodyData = request.httpBody, let bodyString = String(data: bodyData, encoding: .utf8) {
            print("Body:\n\(bodyString)")
        } else {
            print("Body: (Not available or not UTF8)")
        }
        print("-----------------------------")
        // --- End Print Edit Request Details ---

        do {
            print("➡️ Attempting image edit. ID: \(imageID)")
            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                print("❌ ERROR: Did not receive a valid HTTP response for edit.")
                throw URLError(.badServerResponse)
            }
            
            print("⬅️ Received Edit Response Status: \(httpResponse.statusCode)")
            if let responseString = String(data: data, encoding: .utf8) {
                print("⬅️ Received Edit Response Body:\n\(responseString)")
            } else {
                print("⚠️ Could not decode edit response body as UTF8 string.")
            }

            if httpResponse.statusCode == 200 {
                let editResponse = try JSONDecoder().decode(EditResponseBody.self, from: data)

                guard editResponse.ok, let imageUrlString = editResponse.url, let imageURL = URL(string: imageUrlString) else {
                    print("❌ Edit API call succeeded ('ok': \(editResponse.ok)) but no valid image URL received (\(editResponse.url ?? "nil")).")
                    throw URLError(.badServerResponse, userInfo: ["reason": "API indicated failure or missing image URL"])
                }

                print("⬇️ Downloading edited image from: \(imageURL)")
                let (imageData, imageDownloadResponse) = try await URLSession.shared.data(from: imageURL)
                
                guard let imageHttpResponse = imageDownloadResponse as? HTTPURLResponse, imageHttpResponse.statusCode == 200 else {
                     print("❌ Failed to download image from S3 URL. Status: \((imageDownloadResponse as? HTTPURLResponse)?.statusCode ?? -1)")
                     throw URLError(.badServerResponse, userInfo: ["reason": "Failed to download image from S3"])
                }

                guard let downloadedImage = UIImage(data: imageData) else {
                    print("❌ Failed to decode the downloaded image.")
                    throw URLError(.cannotDecodeContentData)
                }
                print("✅ Edited image downloaded successfully.")
                
                return (editedImage: downloadedImage, summary: editResponse.summary ?? "Edit applied successfully.")

            } else { // Handle non-200 status codes specifically
                let errorBody = String(data: data, encoding: .utf8) ?? "N/A"
                print("❌ Image edit API error: HTTP \(httpResponse.statusCode) - \(errorBody)")
                throw URLError(.badServerResponse, userInfo: [
                    NSLocalizedDescriptionKey: "Server returned status \(httpResponse.statusCode)",
                    "statusCode": httpResponse.statusCode,
                    "responseBody": errorBody
                ])
            }
        } catch let error as URLError where error.code == .unsupportedURL {
            // Catch the specific unsupported URL error
            print("❌❌❌ CAUGHT UNSUPPORTED URL ERROR. Check the endpoint URL string: \(endpointString)")
            throw error // Re-throw it after logging
        } catch { // Catch any other errors (network, decoding, etc.)
            print("❌ Error during image editing request/processing: \(error.localizedDescription)")
            throw error
        }
    }
}
