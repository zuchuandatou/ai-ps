//
//  photoerApp.swift
//  photoer
//
//  Created by 刘骐铭 on 9/23/25.
//

import SwiftUI

@main
struct photoerApp: App {
    @StateObject private var userVM = UserViewModel()

    var body: some Scene {
        WindowGroup {
            if userVM.isLoggedIn {
                            UploadPhotoView()
                                .environmentObject(userVM)
                        } else {
                            LoginView()
                                .environmentObject(userVM)
                        }
        }
    }
}


