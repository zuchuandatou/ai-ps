//
//  LoginViewViewModel.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import Foundation
import SwiftUI
import Combine

class LoginViewViewModel: ObservableObject {
    @Published var email = ""
    @Published var password = ""
    @Published var isLoggedIn = false
    @Published var isRegistered = false
    @Published var loginError: String?
    @Published var history: [String] = []
    
    func login() {
        // Basic check – you'd use Firebase or similar in a real app
        if email == "test@example.com" && password == "123456" {
            isLoggedIn = true
            loginError = nil
        } else {
            loginError = "Invalid credentials"
        }
    }
    
    func register(email: String, password: String) {
        // Placeholder for real registration logic
        self.email = email
        self.password = password
        isRegistered = true
    }
    
    func logout() {
        isLoggedIn = false
        email = ""
        password = ""
    }
}
