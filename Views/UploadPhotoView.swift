//
//  UploadPhotoView.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import SwiftUI
import PhotosUI

struct UploadPhotoView: View {
    @EnvironmentObject var userVM: UserViewModel // ✅ INJECT THE VIEWMODEL
    @State private var selectedImageData: Data?
    @State private var selectedImage: UIImage?
    @State private var photoItem: PhotosPickerItem?
    @State private var isLoadingImage = false
    @State private var isNavigatingToModifier = false // Renamed for clarity
    @State private var isUploading = false // For loading indicator
    @State private var uploadError: String?
    @State private var uploadedImageID: String? // ✅ Crucial for passing the ID

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Upload a Photo")
                    .font(.title)
                    .bold()

                if let image = selectedImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxHeight: 300)
                        .cornerRadius(12)
                        .padding()
                } else {
                    Rectangle()
                        .fill(Color.gray.opacity(0.2))
                        .frame(height: 300)
                        .cornerRadius(12)
                        .overlay(Text("No image selected").foregroundColor(.gray))
                        .padding()
                }

                PhotosPicker(selection: $photoItem, matching: .images) {
                    Text("Select Photo")
                        .font(.headline)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(Color.blue)
                        .foregroundColor(.white)
                        .cornerRadius(10)
                        .padding(.horizontal)
                }
                .onChange(of: photoItem) { _, newItem in
                Task {
                    
                    if let item = newItem {
                        do {
                            if let data = try await item.loadTransferable(type: Data.self),
                               let uiImage = UIImage(data: data) {
                                selectedImageData = data
                                selectedImage = uiImage
                                print("✅ Image successfully loaded — size: \(data.count) bytes")
                            } else {
                                print("⚠️ Failed to decode UIImage from data")
                            }
                        } catch {
                            print("❌ Error loading image: \(error)")
                            }
                        }
                    }
                }

                if isUploading {
                                    ProgressView("Uploading...")
                                        .padding()
                                } else {
                                    Button(action: {
                                        // ✅ CALL THE UPLOAD FUNCTION
                                        Task {
                                            guard let imageData = selectedImageData else { return }
                                            isUploading = true
                                            uploadError = nil
                                            do {
                                                // ✅ Capture the imageID returned by the uploadPhoto function
                                                self.uploadedImageID = try await userVM.uploadPhoto(imageData: imageData)
                                                if self.uploadedImageID != nil {
                                                    isNavigatingToModifier = true
                                                } else {
                                                    uploadError = "Upload succeeded but failed to get image ID."
                                                }
                                            } catch {
                                                print("❌ Failed to upload photo: \(error)") // Log the full error for debugging
                                                uploadError = "Upload failed: \(error.localizedDescription). Please try again."
                                            }
                                            isUploading = false
                                        }
                                    }) {
                                        Text(isUploading ? "Uploading..." : "Upload Photo")
                                            .font(.headline)
                                            .foregroundColor(.white)
                                            .padding()
                                            .frame(maxWidth: .infinity)
                                            .background(selectedImage == nil || isUploading ? Color.gray : Color.blue)
                                            .cornerRadius(10)
                                    }
                                    .disabled(selectedImage == nil)
                                    .padding()
                                }

                            if let error = uploadError {
                                    Text(error)
                                        .foregroundColor(.red)
                                        .padding(.horizontal)
                                }
            }
            .navigationTitle("Upload Photo")
            .navigationDestination(isPresented: $isNavigatingToModifier) {
                // ✅ Pass both the UIImage and the imageID
                if let image = selectedImage, let imageID = uploadedImageID {
                    ImageModifierView(image: image, imageID: imageID)
                } else {
                    Text("Error: Could not load image or image ID for editing.")
                }
            }
        }
    }
}

#Preview {
    UploadPhotoView()
}


