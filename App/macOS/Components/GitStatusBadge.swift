import SwiftUI

struct GitStatusBadge: View {
    let kind: GitChangeKind

    var body: some View {
        Text(kind.statusSymbol)
            .font(.system(size: 9, weight: .medium, design: .rounded))
            .foregroundStyle(kind.color)
            .frame(width: 16, height: 16)
            .background {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(kind.color, lineWidth: 1)
            }
    }
}
