//
//  UIKitSwiftUIInarop.swift
//  IDownloader
//
//  Created by Daniil Vinogradov on 01/11/2023.
//

import SwiftUI
import UIKit

private struct GenericControllerView: UIViewControllerRepresentable {
    let viewController: UIViewController
    typealias UIViewControllerType = UIViewController

    func makeUIViewController(context: Context) -> UIViewController {
        viewController
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) { /* Ignore */ }
}

extension View {
    @MainActor
    var asController: UIHostingController<Self> {
        let vc = UIHostingController<Self>(rootView: self)
        return vc
    }
}

extension UIViewController {
    var asView: some View {
        GenericControllerView(viewController: self)
    }
}
