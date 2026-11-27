//
//  Item.swift
//  FiveEggs
//
//  Created by 曹恩铭 on 2026/11/27.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
