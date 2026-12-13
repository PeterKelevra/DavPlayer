import SwiftUI

/// Cabecera de las pantallas principales: título grande a la izquierda y los iconos a su derecha,
/// en la misma línea (en vez de una fila de iconos encima del título grande).
struct ScreenHeader<Trailing: View>: ViewModifier {
    let title: String
    @ViewBuilder let trailing: () -> Trailing

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)              // se sigue usando para el botón "atrás"
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1) }   // oculta el título centrado
                if #available(iOS 26.0, *) {
                    ToolbarItem(placement: .topBarLeading) { titleView }
                        .sharedBackgroundVisibility(.hidden)
                } else {
                    ToolbarItem(placement: .topBarLeading) { titleView }
                }
                ToolbarItemGroup(placement: .topBarTrailing) { trailing() }
            }
    }

    private var titleView: some View {
        Text(title)
            .font(.title.bold())
            .lineLimit(1)
            .fixedSize()
            .accessibilityAddTraits(.isHeader)
    }
}

extension View {
    func screenHeader<Trailing: View>(_ title: String, @ViewBuilder trailing: @escaping () -> Trailing) -> some View {
        modifier(ScreenHeader(title: title, trailing: trailing))
    }

    func screenHeader(_ title: String) -> some View {
        modifier(ScreenHeader(title: title, trailing: { EmptyView() }))
    }
}
