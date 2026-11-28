import Foundation

// Live TV shapes beyond the guide entry (`JellyfinProgramDTO`), measured on a
// 12.4 server with an M3U tuner and an XMLTV guide (docs/jellyfin/05-plan.md
// J-09).

/// One `GET /LiveTv/Recordings` entry: the item as the catalog maps it, plus
/// the airing it is being recorded from. Only an entry still recording names
/// the airing (`ChannelName`, `StartDate`, `EndDate`, `Status`; `ChannelId`
/// is null on 12.4); a finished one is a plain library item.
struct JellyfinRecordingDTO: Decodable, Sendable {
    let item: JellyfinItemDTO
    let channelID: String?
    let channelName: String?
    let startDate: JellyfinDate?
    let endDate: JellyfinDate?
    /// `RecordingStatus`: `New`, `InProgress`, `Completed`, `Cancelled`,
    /// `ConflictedOk`, `ConflictedNotOk`, `Error`.
    let status: String?

    init(from decoder: any Decoder) throws {
        item = try JellyfinItemDTO(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        channelID = try container.decodeIfPresent(String.self, forKey: .channelID)
        channelName = try container.decodeIfPresent(String.self, forKey: .channelName)
        startDate = try container.decodeIfPresent(JellyfinDate.self, forKey: .startDate)
        endDate = try container.decodeIfPresent(JellyfinDate.self, forKey: .endDate)
        status = try container.decodeIfPresent(String.self, forKey: .status)
    }

    enum CodingKeys: String, CodingKey {
        case channelID = "ChannelId"
        case channelName = "ChannelName"
        case startDate = "StartDate"
        case endDate = "EndDate"
        case status = "Status"
    }
}
