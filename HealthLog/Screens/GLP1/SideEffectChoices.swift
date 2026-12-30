import Foundation

/// What the add sheet of the side-effect log offers: the server's list where
/// there is one, else the built-in groups (#302).
struct SideEffectChoices: Equatable {
    let groups: [SideEffectTaxonomy.Group]
    /// In UTF-16 units, as the server counts.
    let noteLimit: Int

    /// The server's list, as it words and orders it.
    init(_ taxonomy: SideEffectTaxonomy) {
        groups = taxonomy.groups.filter { !$0.entries.isEmpty }
        noteLimit = taxonomy.noteMaxLength
    }

    /// The built-in list: for a server before 1.51.0, and offline as long as
    /// no list of this medication was read.
    init(builtIn categories: [SideEffectKind.Category], headacheOffered: Bool) {
        groups = categories.map { category in
            SideEffectTaxonomy.Group(
                key: category.rawValue,
                label: SideEffectsLogbookSection.categoryLabel(category),
                entries: category.pickerKinds(headacheOffered: headacheOffered).map {
                    SideEffectTaxonomy.Entry(entry: $0.rawValue, label: SideEffectsLogbookSection.kindLabel($0))
                }
            )
        }
        noteLimit = SideEffectTaxonomy.noteLimit
    }

    /// `builtIn` stands in while the server's list is not known.
    static func offered(
        _ taxonomy: SideEffectTaxonomy?,
        builtIn: [SideEffectKind.Category],
        featureKeys: String?
    ) -> SideEffectChoices {
        if let taxonomy, ServerFeatureKeys.isOpen(.sideEffectTaxonomy, in: featureKeys) { return SideEffectChoices(taxonomy) }
        return SideEffectChoices(
            builtIn: builtIn,
            headacheOffered: ServerFeatureKeys.isOpen(.sideEffectHeadache, in: featureKeys)
        )
    }

    /// Preselected when the sheet opens.
    var first: String {
        groups.first?.entries.first?.entry ?? SideEffectKind.nausea.rawValue
    }

    func needsNote(_ entry: String) -> Bool {
        groups.lazy.flatMap(\.entries).first { $0.entry == entry }?.noteRequired == true
    }

    func canSave(_ entry: String, note: String) -> Bool {
        !needsNote(entry) || !note.isEmpty
    }
}
