import SwiftUI

/// The shared layout of the pages: one heading, one column, and groups of rows below it.
struct Page<Content: View>: View {
    let title: String
    let about: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 32) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(title).font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Text(about).foregroundStyle(.quiet).fixedSize(horizontal: false, vertical: true)
                }
                content
            }
            .frame(maxWidth: 640, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.vertical, 36)
            .frame(maxWidth: .infinity)
        }
        // The heading on the page says it already.
        .toolbar(removing: .title)
    }
}

/// Rows in one card, with lines between them.
struct RowGroup<Rows: View, Accessory: View>: View {
    let title: String?
    let rows: Rows
    let accessory: Accessory

    init(_ title: String? = nil, @ViewBuilder rows: () -> Rows, @ViewBuilder accessory: () -> Accessory) {
        self.title = title
        self.rows = rows()
        self.accessory = accessory()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 8) {
                    Text(title).font(.headline).accessibilityAddTraits(.isHeader)
                    Spacer()
                    accessory
                }
                .frame(minHeight: 24)
            }
            VStack(spacing: 0) {
                Group(subviews: rows) { subviews in
                    ForEach(subviews) { row in
                        if row.id != subviews.first?.id { Divider() }
                        row
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 8)
                            .frame(minHeight: 44)
                    }
                }
            }
            .padding(.horizontal, 14)
            .card()
        }
    }
}

extension RowGroup where Accessory == EmptyView {
    init(_ title: String? = nil, @ViewBuilder rows: () -> Rows) {
        self.init(title, rows: rows, accessory: { EmptyView() })
    }
}

/// A name with a detail below it, and controls at the end.
struct DetailRow<Controls: View>: View {
    let title: String
    let detail: String
    var isProblem = false
    @ViewBuilder let controls: Controls

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(1)
                Text(detail).font(.callout).foregroundStyle(isProblem ? AnyShapeStyle(.caution) : AnyShapeStyle(.quiet))
            }
            Spacer(minLength: 12)
            controls
        }
    }
}

extension Text {
    /// An example in an empty field, quiet enough not to look like something the user typed.
    static func hint(_ text: String) -> Text { Text(text).foregroundStyle(.quiet) }
}

extension View {
    /// Help text below a group in a form. Forms align it to the right unless told otherwise.
    func footnote() -> some View {
        foregroundStyle(.quiet)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}
