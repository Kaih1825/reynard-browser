//
//  AddWebAppActivity.swift
//  Reynard
//

import UIKit

@MainActor
final class AddWebAppActivity: UIActivity {
    static let identifier = UIActivity.ActivityType("com.minh-ton.Reynard.AddWebAppActivity")
    private let url: URL
    
    init(url: URL) {
        self.url = url
        super.init()
    }
    
    override class var activityCategory: UIActivity.Category { .action }
    override var activityType: UIActivity.ActivityType? { Self.identifier }
    override var activityTitle: String? { NSLocalizedString("Add to Home Screen (Web App)", comment: "") }
    override var activityImage: UIImage? { UIImage(systemName: "plus.app") }
    
    override func canPerform(withActivityItems activityItems: [Any]) -> Bool {
        return url.scheme == "https" || url.scheme == "http"
    }
    
    override func perform() {
        activityDidFinish(true)
    }
}
