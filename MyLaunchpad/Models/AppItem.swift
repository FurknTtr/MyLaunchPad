//
//  AppItem.swift
//  MyLaunchpad
//
//  Created by Furkan Tatar on 23.05.2026.
//


import Foundation
import AppKit

/// nonisolated: uygulama taraması arka planda yapıldığı için orada da oluşturulabilmeli
nonisolated struct AppItem: Identifiable, Sendable {
    // Kimlik olarak dosya yolu: liste yenilendiğinde mevcut simgeler
    // baştan çizilmez, sadece eklenen/silinen değişir
    var id: String { path }
    /// Klasörlerde kullanıcı adını değiştirebilir
    var name: String
    let path: String
    let icon: NSImage
    let creationDate: Date
    let isSystemApp: Bool
    /// Gerçek bir uygulama değil, bir klasörün simgesi (path = klasör kimliği)
    var isFolder: Bool = false
}

/// Klasörün kaydedilen hali: adı ve içindeki uygulamaların sırası
struct FolderRecord: Codable {
    let id: String
    var name: String
    var appPaths: [String]
}

extension Array {
    func chunked(into size: Int) -> [[Element]] {
        stride(from: 0, to: count, by: size).map {
            Array(self[$0 ..< Swift.min($0 + size, count)])
        }
    }
}
