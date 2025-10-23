import SwiftUI

struct ContentView: View {
    // Get the shared UserViewModel from the environment
    @EnvironmentObject var userVM: UserViewModel

    var body: some View {
        // If the user is logged in, show the Upload Photo screen first.
        // Otherwise, show the LoginView.
        if userVM.isLoggedIn {
            UploadPhotoView()
        } else {
            LoginView()
        }
        // ❌ REMOVE THIS LINE: .environmentObject(userVM)
    }
}

#Preview {
    ContentView()
        .environmentObject(UserViewModel()) // Keep this for the preview
}

