//
//  RegisterView.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import SwiftUI

struct RegisterView: View {
    @EnvironmentObject var userVM: UserViewModel
    @Environment(\.dismiss) var dismiss
    
    @State private var email = ""
    @State private var password = ""
    @State private var confirmPassword = ""

    var body: some View {
        VStack(spacing: 20) {
            Text("Register").font(.largeTitle).bold()
            
            TextField("Email", text: $email)
                .textFieldStyle(RoundedBorderTextFieldStyle())
            SecureField("Password", text: $password)
                .textFieldStyle(RoundedBorderTextFieldStyle())
            SecureField("Confirm Password", text: $confirmPassword)
                .textFieldStyle(RoundedBorderTextFieldStyle())

            if password != confirmPassword && !confirmPassword.isEmpty {
                Text("Passwords do not match").foregroundColor(.red)
            }

            Button("Register") {
                if password == confirmPassword {
                    userVM.register(email: email, password: password)
                    dismiss() // back to login
                }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
    }
}


#Preview {
    RegisterView()
}


