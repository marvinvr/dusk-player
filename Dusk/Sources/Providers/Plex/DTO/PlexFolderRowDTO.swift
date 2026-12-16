import Foundation

/// One row of `/library/sections/{id}/folder`: a directory, which is only a
/// `title` and a `key` ending in `folder?parent=<id>`, or a file, which is the
/// ordinary metadata item. A row that is neither decodes to nothing instead
/// of failing the page.
struct PlexFolderRowDTO: Decodable {
    let item: PlexItemDTO?
    let folder: LibraryFolder?

    private enum CodingKeys: String, CodingKey {
        case ratingKey, key, title
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard !container.contains(.ratingKey) else {
            item = try? PlexItemDTO(from: decoder)
            folder = nil
            return
        }
        item = nil
        guard let key = try? container.decode(String.self, forKey: .key),
              let title = try? container.decode(String.self, forKey: .title),
              let parent = URLComponents(string: key)?.queryItems?.first(where: { $0.name == "parent" })?.value,
              !parent.isEmpty else {
            folder = nil
            return
        }
        folder = LibraryFolder(id: parent, title: title)
    }
}
