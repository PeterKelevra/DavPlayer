import Foundation
import Testing
@testable import DavCore

@Suite struct FilenameParserTests {
    @Test func movieWithYear() {
        let p = FilenameParser.parse("The.Matrix.1999.1080p.BluRay.x264-GRP.mkv")
        #expect(p.title == "The Matrix")
        #expect(p.year == 1999)
        #expect(p.episode == nil)
        #expect(p.quality == "1080p")
    }

    @Test func movieWithNumericTitle() {
        let p = FilenameParser.parse("2001.A.Space.Odyssey.1968.2160p.UHD.mkv")
        #expect(p.title == "2001 A Space Odyssey")
        #expect(p.year == 1968)
        #expect(p.quality == "2160p")
    }

    @Test func movieParenthesisYear() {
        let p = FilenameParser.parse("Dune Part Two (2024) [2160p HDR].mkv")
        #expect(p.title == "Dune Part Two")
        #expect(p.year == 2024)
    }

    @Test func episodeSxxExx() {
        let p = FilenameParser.parse("Game.of.Thrones.S01E02.720p.HDTV.mkv")
        #expect(p.title == "Game of Thrones")
        #expect(p.season == 1)
        #expect(p.episode == 2)
    }

    @Test func episodeWithYearInTitle() {
        let p = FilenameParser.parse("Doctor.Who.2005.S03E10.Blink.mkv")
        #expect(p.title == "Doctor Who")
        #expect(p.year == 2005)
        #expect(p.season == 3 && p.episode == 10)
    }

    @Test func episode1x02() {
        let p = FilenameParser.parse("Friends 1x02 The One with the Sonogram.avi")
        #expect(p.title == "Friends")
        #expect(p.season == 1 && p.episode == 2)
    }

    @Test func spanishCapFormat() {
        let p = FilenameParser.parse("[www.example.com] La Casa de Papel - Temporada 2 [HDTV][Cap.205][Castellano].mkv")
        #expect(p.title == "La Casa de Papel")
        #expect(p.season == 2)
        #expect(p.episode == 5)
    }

    @Test func seasonPackFolderGivesTitle() {
        let f = MediaFile(serverID: UUID(), path: "/torrents/Breaking.Bad.S02.1080p.BluRay/03.mkv")
        let p = FilenameParser.parse(file: f)
        #expect(p.title == "Breaking Bad")
        #expect(p.season == 2)
    }

    @Test func folderGivesYearForMovie() {
        let f = MediaFile(serverID: UUID(), path: "/torrents/Inception (2010) 1080p/inception.mkv")
        let p = FilenameParser.parse(file: f)
        #expect(p.title == "inception")
        #expect(p.year == 2010)
    }

    @Test func stripsWebsiteDomainsAndBDTag() {
        let p = FilenameParser.parse("Paddington 2 BD1080.www.descargas2020.com.mkv")
        #expect(p.title == "Paddington 2")
        #expect(p.quality == "1080p")
        #expect(p.part == nil)
    }

    @Test func gluedPartNumber() {
        let p = FilenameParser.parse("comunidad1M1080.www.newpct.com.mkv")
        #expect(p.title == "comunidad")
        #expect(p.part == 1)
        #expect(p.quality == "1080p")
    }

    @Test func explicitPartMarkers() {
        #expect(FilenameParser.parse("Avatar.2009.CD2.avi").part == 2)
        #expect(FilenameParser.parse("Avatar.2009.CD2.avi").title == "Avatar")
        #expect(FilenameParser.parse("Lawrence.of.Arabia.1962.Disc1.mkv").part == 1)
        // "Part 1" es parte del título real, no un marcador de parte.
        #expect(FilenameParser.parse("Harry.Potter.and.the.Deathly.Hallows.Part.1.2010.1080p.mkv").title == "Harry Potter and the Deathly Hallows Part 1")
    }

    @Test func spanishReleaseTagsInFolder() {
        let p = FilenameParser.parse("Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px][AC3 5.1-DTS 5.1-Castellano]")
        #expect(p.title == "Tetralogia El Señor de los Anillos")
        #expect(p.quality == "1080p")
    }

    @Test func samplesAreSkipped() {
        #expect(FilenameParser.isSample("movie-sample.mkv"))
        #expect(!FilenameParser.isSample("The.Simpsons.S01E01.mkv"))
    }
}

@Suite struct LibraryBuilderTests {
    @Test func groupsEpisodesIntoOneSeries() {
        let id = UUID()
        let files = [
            MediaFile(serverID: id, path: "/t/Show.S01E01.mkv"),
            MediaFile(serverID: id, path: "/t/Show.S01E02.mkv"),
            MediaFile(serverID: id, path: "/t/Movie.2020.mkv"),
        ]
        let groups = LibraryBuilder().group(files)
        #expect(groups.count == 2)
        #expect(groups.first { $0.kind == .series }?.files.count == 2)
    }

    @Test func overridesRegroupAndRename() {
        let id = UUID()
        let parts = (1...2).map { MediaFile(serverID: id, path: "/t/x/comunidad\($0)M1080.mkv") }
        let newEpisode = MediaFile(serverID: id, path: "/t/Show.S01E03.mkv")
        let ov = MatchOverride(title: "The Fellowship of the Ring", year: 2001, kind: .movie, imdbID: "tt0120737")
        let showOv = MatchOverride(title: "Real Show", year: nil, kind: .series, imdbID: nil)
        var overrides = [String: MatchOverride]()
        parts.forEach { overrides[MatchOverride.fileKey($0.id)] = ov }
        overrides[MatchOverride.groupKey("series|show")] = showOv   // por nombre detectado
        let groups = LibraryBuilder().group(parts + [newEpisode], overrides: overrides)
        #expect(groups.count == 2)
        let movie = groups.first { $0.kind == .movie }
        #expect(movie?.title == "The Fellowship of the Ring")
        #expect(movie?.files.count == 2)
        #expect(movie?.override?.imdbID == "tt0120737")
        let show = groups.first { $0.kind == .series }
        #expect(show?.title == "Real Show")
        #expect(show?.naturalKeys == ["series|show"])
    }

    @Test func dedupesFilesInSeveralFolders() {
        let id = UUID(), id2 = UUID()
        let a = MediaFile(serverID: id, path: "/links/Show.S01E01.mkv", size: 100)
        let b = MediaFile(serverID: id, path: "/torrents/Show.S01/Show.S01E01.mkv", size: 100)
        let other = MediaFile(serverID: id, path: "/torrents/Show.S01/Show.S01E02.mkv", size: 100)
        let otherServer = MediaFile(serverID: id2, path: "/links/Show.S01E01.mkv", size: 100)
        let differentSize = MediaFile(serverID: id, path: "/torrents/Otra/Show.S01E01.mkv", size: 200)
        #expect(LibraryBuilder.dedupe([a, b, other, otherServer, differentSize]) == [b, other, otherServer, differentSize])
        // Si la copia de /links es la descargada, se conserva esa
        #expect(LibraryBuilder.dedupe([a, b]) { $0 == a } == [a])
        // El mismo servidor añadido dos veces: misma ruta en los dos
        let twin = MediaFile(serverID: id2, path: b.path, size: 100)
        #expect(LibraryBuilder.dedupe([b, twin], serverKey: { _ in "rd|user" }) == [b])
    }

    @Test func groupsMovieParts() {
        let id = UUID()
        let folder = "/torrents/Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px]"
        let files = (1...4).map { MediaFile(serverID: id, path: "\(folder)/comunidad\($0)M1080.www.newpct.com.mkv") }
        let groups = LibraryBuilder().group(files)
        #expect(groups.count == 1)
        #expect(groups.first?.kind == .movie)
        #expect(groups.first?.files.count == 4)
    }
}

@Suite struct WebDAVTests {
    @Test func parsesMultistatus() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <D:multistatus xmlns:D="DAV:">
          <D:response><D:href>/torrents/</D:href><D:propstat><D:prop>
            <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>/torrents/My%20Movie%20(2020)/</D:href><D:propstat><D:prop>
            <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
          <D:response><D:href>https://dav.example.com/torrents/a%20b.mkv</D:href><D:propstat><D:prop>
            <D:resourcetype/><D:getcontentlength>12345</D:getcontentlength>
            <D:getlastmodified>Mon, 02 Jan 2023 10:00:00 GMT</D:getlastmodified></D:prop></D:propstat></D:response>
        </D:multistatus>
        """
        let items = try PropfindParser.parse(Data(xml.utf8))
        #expect(items.count == 3)
        #expect(items[1].path == "/torrents/My Movie (2020)/")
        #expect(items[1].isDirectory)
        #expect(items[2].path == "/torrents/a b.mkv")
        #expect(items[2].size == 12345)
        #expect(items[2].modified != nil)
        #expect(!items[2].isDirectory)
    }

    @Test func buildsURLs() {
        let cfg = ServerConfig(name: "RD", baseURL: URL(string: "https://dav.example.com/base")!, username: "u")
        let c = WebDAVClient(config: cfg, password: "p@ss")
        #expect(c.url(for: "/torrents/a b.mkv").absoluteString == "https://dav.example.com/base/torrents/a%20b.mkv")
        #expect(c.url(for: "/base/torrents/x.mkv").absoluteString == "https://dav.example.com/base/torrents/x.mkv")
        #expect(c.authenticatedURL(for: "/x.mkv").absoluteString == "https://u:p%40ss@dav.example.com/base/x.mkv")
    }
}

@Suite struct ExternalPlayerTests {
    @Test func vlcURL() {
        let url = ExternalPlayer.vlc.launchURL(for: URL(string: "https://h/a%20b.mkv")!)!
        #expect(url.absoluteString == "vlc-x-callback://x-callback-url/stream?url=https%3A%2F%2Fh%2Fa%2520b%2Emkv")
    }
}

@Suite struct CinemetaPickTests {
    @Test func prefersExactTitleAndYear() {
        let results = [
            CinemetaClient.SearchResult(id: "tt1", name: "Dune", releaseInfo: "1984", poster: nil, type: "movie"),
            CinemetaClient.SearchResult(id: "tt2", name: "Dune", releaseInfo: "2021", poster: nil, type: "movie"),
        ]
        #expect(CinemetaClient.pickBest(results, title: "Dune", year: 2021)?.id == "tt2")
    }
}

@Suite struct SubtitleTests {
    @Test func keepsOnlySpanishAndEnglish() throws {
        let json = """
        {"subtitles":[
          {"id":"1","url":"https://s/1","lang":"spa","subtitleFileName":"a.srt"},
          {"id":"2","url":"https://s/2","lang":"ces"},
          {"id":"3","url":"https://s/3","lang":"eng","movieReleaseName":"Movie.2020.1080p"},
          {"id":"4","url":"https://s/4","lang":"pob"},
          {"id":"1","url":"https://s/1","lang":"spa"}
        ]}
        """
        let subs = try SubtitleClient.parse(Data(json.utf8))
        #expect(subs.map(\.id) == ["1", "3"])
        #expect(subs[0].language == .spanish)
        #expect(subs[1].displayName == "Movie.2020.1080p")
    }
}
