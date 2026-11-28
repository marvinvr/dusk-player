import Foundation

/// Live TV (02 §15). Shapes measured on a 12.4 server with an M3U tuner and
/// an XMLTV guide (docs/jellyfin/05-plan.md J-09); the tune is
/// `JellyfinAPI.playbackInfo` on the channel with `AutoOpenLiveStream`.
extension JellyfinAPI {
    /// `IsEnabled` is true on every server, and `Services[].Tuners` is empty
    /// even with a tuner set up, so neither says whether there is Live TV.
    static func liveTVInfo() -> JellyfinRequest<JellyfinLiveTVInfoDTO> {
        .json(.get, "/LiveTv/Info")
    }

    static func guideInfo() -> JellyfinRequest<JellyfinGuideInfoDTO> {
        .json(.get, "/LiveTv/GuideInfo")
    }

    /// The user's channels in channel-number order (favourites first with
    /// `enableFavoriteSorting`). `CurrentProgram` carries no `Overview`
    /// unless asked for in `fields`.
    static func channels(limit: Int? = nil, addCurrentProgram: Bool = true,
                         enableFavoriteSorting: Bool = true) -> JellyfinRequest<Items> {
        var query = JellyfinQuery()
        query.add("limit", limit)
        query.add("addCurrentProgram", addCurrentProgram)
        query.add("enableFavoriteSorting", enableFavoriteSorting)
        query.add("enableUserData", false)
        return .json(.get, "/LiveTv/Channels", query: query.items, isUserScoped: true)
    }

    /// Guide entries, sorted by start. Both bounds are inclusive: an entry
    /// that ends exactly at `MinEndDate` or starts exactly at `MaxStartDate`
    /// is in the answer. No `ChannelIds` means every channel.
    static func programs(_ programsQuery: JellyfinProgramsQueryDTO) -> JellyfinRequest<JellyfinQueryResult<JellyfinProgramDTO>> {
        let body = JellyfinRequestBody { context in
            var programsQuery = programsQuery
            if programsQuery.userID == nil { programsQuery.userID = context.userID }
            return programsQuery
        }
        return .json(.post, "/LiveTv/Programs", body: body)
    }

    /// The user's recordings. One still recording names its airing
    /// (`ChannelName`, `StartDate`; `ChannelId` is null); a finished one only
    /// keeps its title and `DateCreated` (`JellyfinLiveTVMapper.recording`).
    static func recordings() -> JellyfinRequest<JellyfinQueryResult<JellyfinRecordingDTO>> {
        var query = JellyfinQuery()
        query.add("fields", list: [JellyfinItemField.overview, .dateCreated, .mediaSources, JellyfinItemField(rawValue: "ChannelInfo")])
        query.add("enableUserData", true)
        return .json(.get, "/LiveTv/Recordings", query: query.items, isUserScoped: true)
    }

    /// Ends an opened live stream. A stopped report that names the stream
    /// closes it too; closing one that is already closed is a `204` as well.
    static func closeLiveStream(liveStreamID: String) -> JellyfinRequest<JellyfinNoContent> {
        .noContent(.post, "/LiveStreams/Close", query: [URLQueryItem(name: "liveStreamId", value: liveStreamID)])
    }
}
