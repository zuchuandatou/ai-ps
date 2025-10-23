//
//  User.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import Foundation

struct User: Codable {
    let id: String
    let name: String
    let email: String
    let joined: TimeInterval
}
