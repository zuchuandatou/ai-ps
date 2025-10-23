import SwiftUI

struct DashboardView: View {
    @EnvironmentObject var userVM: UserViewModel

    // Define the layout for our two-column grid
    private let columns: [GridItem] = [
        GridItem(.flexible(), spacing: 16),
        GridItem(.flexible(), spacing: 16)
    ]

    var body: some View {
        NavigationStack {
            VStack {
                // Check the correct array: savedImages
                if userVM.savedImages.isEmpty {
                    Spacer()
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.largeTitle)
                        .foregroundColor(.gray)
                    Text("No Saved Images")
                        .font(.headline)
                        .padding(.top, 8)
                    Text("Edit a photo and tap the save icon to add it here.")
                        .font(.subheadline)
                        .foregroundColor(.gray)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                    Spacer()
                } else {
                    // Use a ScrollView and LazyVGrid to display images
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 16) {
                            ForEach(userVM.savedImages, id: \.self) { savedImage in
                                Image(uiImage: savedImage)
                                    .resizable()
                                    .scaledToFill()
                                    .frame(minWidth: 0, maxWidth: .infinity)
                                    .aspectRatio(1, contentMode: .fill)
                                    .cornerRadius(12)
                                    .clipped()
                            }
                        }
                        .padding()
                    }
                }
            }
            .navigationTitle("Dashboard")
            .toolbar {
                // Add the Log Out button to the top-right corner
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Log Out") {
                        // This assumes your app will automatically show the LoginView
                        // when the user is logged out.
                        userVM.logout()
                    }
                }
            }
        }
    }
}


#Preview {
    // Create a sample ViewModel with a dummy image for the preview
    let previewVM = UserViewModel()
    if let dummyImage1 = UIImage(systemName: "photo.artframe"),
       let dummyImage2 = UIImage(systemName: "moon.stars") {
        previewVM.addImageToDashboard(dummyImage1)
        previewVM.addImageToDashboard(dummyImage2)
    }
    
    return DashboardView()
        .environmentObject(previewVM)
}
