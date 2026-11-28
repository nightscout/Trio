import SwiftUI
import Swinject

protocol BaseView: View {
    associatedtype StateModelType: StateModel
    var resolver: Resolver { get }
    var state: StateModelType { get }
    func configureView()
    func configureView(_ configure: (() -> Void)?)
}

extension BaseView {
    func configureView() {
        configureView(nil)
    }

    func configureView(_ configure: (() -> Void)?) {
        if state.isInitial {
            configure?()
            state.resolver = resolver
            state.isInitial = false
        }
    }
}
