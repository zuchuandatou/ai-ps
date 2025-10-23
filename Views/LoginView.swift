//
//  LoginView.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import SwiftUI

struct LoginView: View {
    @EnvironmentObject var userVM: UserViewModel
    @State private var goToImageMod = false
    @State private var showRegister = false
    
    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Text("Login").font(.largeTitle).bold()

                TextField("Email", text: $userVM.email)
                    .textFieldStyle(RoundedBorderTextFieldStyle()).textInputAutocapitalization(.never)
                SecureField("Password", text: $userVM.password)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                
                if let error = userVM.loginError {
                    Text(error).foregroundColor(.red)
                }

                Button("Login") {
                    userVM.login()
                    if userVM.isLoggedIn {
                        goToImageMod = true
                    }
                }
                .buttonStyle(.borderedProminent)
                
                NavigationLink("Don’t have an account? Register", destination: RegisterView())
            }
            .padding()
            .navigationDestination(isPresented: $goToImageMod) {
                UploadPhotoView()
            }
        }
    }
}

#Preview {
    LoginView().environmentObject(UserViewModel())
}


