//
//  WebAppProfile.swift
//  Reynard
//

import UIKit

/// A configuration profile holding one web clip. Opening it from the Files app
/// lets the user install a Home Screen icon in Settings, and remove it there.
enum WebAppProfile {
    static func write(for app: WebApp, icon: UIImage?) throws -> URL {
        let identifier = "com.minh-ton.Reynard.webapp.\(app.id)"
        var clip: [String: Any] = [
            "PayloadType": "com.apple.webClip.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": "\(identifier).clip",
            "PayloadUUID": UUID().uuidString,
            "Label": app.name,
            "URL": app.launchURL.absoluteString,
            "IsRemovable": true,
            "Precomposed": true,
        ]
        clip["Icon"] = homeScreenIcon(from: icon, name: app.name).pngData()
        
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier,
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "Reynard：\(app.name)",
            "PayloadDescription": "只在主畫面加一個用 Reynard 開啟「\(app.name)」的圖示。",
            "PayloadContent": [clip],
        ]
        let data = try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("Reynard-webapp-\(app.id.prefix(8)).mobileconfig")
        try data.write(to: file, options: .atomic)
        return file
    }
    
    /// A square, opaque icon: the site's favicon on white, or its first letter.
    private static func homeScreenIcon(from favicon: UIImage?, name: String) -> UIImage {
        let side: CGFloat = 180
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            if let favicon {
                favicon.draw(in: CGRect(x: 26, y: 26, width: side - 52, height: side - 52))
            } else {
                let letter = String(name.prefix(1)) as NSString
                let attributes: [NSAttributedString.Key: Any] = [
                    .font: UIFont.systemFont(ofSize: 96, weight: .semibold),
                    .foregroundColor: UIColor.darkGray,
                ]
                let size = letter.size(withAttributes: attributes)
                letter.draw(at: CGPoint(x: (side - size.width) / 2, y: (side - size.height) / 2), withAttributes: attributes)
            }
        }
    }
}
