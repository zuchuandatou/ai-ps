//
//  user.swift
//  photoer
//
//  Created by 刘骐铭 on 9/24/25.
//

import UIKit

struct ChatMessage: Identifiable {
    let id = UUID()
    let prompt: String
    let image: UIImage
}


