package com.davplayer.core

import okhttp3.HttpUrl.Companion.toHttpUrl
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertFalse
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class FilenameParserTests {
    @Test fun movieWithYear() {
        val p = FilenameParser.parse("The.Matrix.1999.1080p.BluRay.x264-GRP.mkv")
        assertEquals("The Matrix", p.title); assertEquals(1999, p.year)
        assertNull(p.episode); assertEquals("1080p", p.quality)
    }

    @Test fun movieWithNumericTitle() {
        val p = FilenameParser.parse("2001.A.Space.Odyssey.1968.2160p.UHD.mkv")
        assertEquals("2001 A Space Odyssey", p.title); assertEquals(1968, p.year); assertEquals("2160p", p.quality)
    }

    @Test fun movieParenthesisYear() {
        val p = FilenameParser.parse("Dune Part Two (2024) [2160p HDR].mkv")
        assertEquals("Dune Part Two", p.title); assertEquals(2024, p.year)
    }

    @Test fun episodeSxxExx() {
        val p = FilenameParser.parse("Game.of.Thrones.S01E02.720p.HDTV.mkv")
        assertEquals("Game of Thrones", p.title); assertEquals(1, p.season); assertEquals(2, p.episode)
    }

    @Test fun episodeWithYearInTitle() {
        val p = FilenameParser.parse("Doctor.Who.2005.S03E10.Blink.mkv")
        assertEquals("Doctor Who", p.title); assertEquals(2005, p.year)
        assertEquals(3, p.season); assertEquals(10, p.episode)
    }

    @Test fun episode1x02() {
        val p = FilenameParser.parse("Friends 1x02 The One with the Sonogram.avi")
        assertEquals("Friends", p.title); assertEquals(1, p.season); assertEquals(2, p.episode)
    }

    @Test fun spanishCapFormat() {
        val p = FilenameParser.parse("[www.example.com] La Casa de Papel - Temporada 2 [HDTV][Cap.205][Castellano].mkv")
        assertEquals("La Casa de Papel", p.title); assertEquals(2, p.season); assertEquals(5, p.episode)
    }

    @Test fun seasonPackFolderGivesTitle() {
        val p = FilenameParser.parse(MediaFile("s", "/torrents/Breaking.Bad.S02.1080p.BluRay/03.mkv"))
        assertEquals("Breaking Bad", p.title); assertEquals(2, p.season)
    }

    @Test fun folderGivesYearForMovie() {
        val p = FilenameParser.parse(MediaFile("s", "/torrents/Inception (2010) 1080p/inception.mkv"))
        assertEquals("inception", p.title); assertEquals(2010, p.year)
    }

    @Test fun stripsWebsiteDomainsAndBDTag() {
        val p = FilenameParser.parse("Paddington 2 BD1080.www.descargas2020.com.mkv")
        assertEquals("Paddington 2", p.title); assertEquals("1080p", p.quality); assertNull(p.part)
    }

    @Test fun gluedPartNumber() {
        val p = FilenameParser.parse("comunidad1M1080.www.newpct.com.mkv")
        assertEquals("comunidad", p.title); assertEquals(1, p.part); assertEquals("1080p", p.quality)
    }

    @Test fun explicitPartMarkers() {
        assertEquals(2, FilenameParser.parse("Avatar.2009.CD2.avi").part)
        assertEquals("Avatar", FilenameParser.parse("Avatar.2009.CD2.avi").title)
        assertEquals(1, FilenameParser.parse("Lawrence.of.Arabia.1962.Disc1.mkv").part)
        assertEquals(
            "Harry Potter and the Deathly Hallows Part 1",
            FilenameParser.parse("Harry.Potter.and.the.Deathly.Hallows.Part.1.2010.1080p.mkv").title,
        )
    }

    @Test fun spanishReleaseTagsInFolder() {
        val p = FilenameParser.parse("Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px][AC3 5.1-DTS 5.1-Castellano]")
        assertEquals("Tetralogia El Señor de los Anillos", p.title); assertEquals("1080p", p.quality)
    }

    @Test fun samplesAreSkipped() {
        assertTrue(FilenameParser.isSample("movie-sample.mkv"))
        assertFalse(FilenameParser.isSample("The.Simpsons.S01E01.mkv"))
    }

    @Test fun normalizedKeyRemovesAccents() {
        assertEquals("el senor de los anillos", FilenameParser.normalizedKey("El Señor de los Anillos"))
    }
}

class LibraryBuilderTests {
    @Test fun groupsEpisodesIntoOneSeries() {
        val files = listOf(MediaFile("s", "/t/Show.S01E01.mkv"), MediaFile("s", "/t/Show.S01E02.mkv"), MediaFile("s", "/t/Movie.2020.mkv"))
        val groups = LibraryBuilder().group(files)
        assertEquals(2, groups.size)
        assertEquals(2, groups.first { it.kind == MediaKind.SERIES }.files.size)
    }

    @Test fun overridesRegroupAndRename() {
        val parts = (1..2).map { MediaFile("s", "/t/x/comunidad${it}M1080.mkv") }
        val newEpisode = MediaFile("s", "/t/Show.S01E03.mkv")
        val ov = MatchOverride("The Fellowship of the Ring", 2001, MediaKind.MOVIE, "tt0120737")
        val showOv = MatchOverride("Real Show", null, MediaKind.SERIES, null)
        val overrides = HashMap<String, MatchOverride>()
        parts.forEach { overrides[MatchOverride.fileKey(it.id)] = ov }
        overrides[MatchOverride.groupKey("series|show")] = showOv
        val groups = LibraryBuilder().group(parts + newEpisode, overrides)
        assertEquals(2, groups.size)
        val movie = groups.first { it.kind == MediaKind.MOVIE }
        assertEquals("The Fellowship of the Ring", movie.title)
        assertEquals(2, movie.files.size)
        assertEquals("tt0120737", movie.override?.imdbID)
        val show = groups.first { it.kind == MediaKind.SERIES }
        assertEquals("Real Show", show.title)
        assertEquals(setOf("series|show"), show.naturalKeys)
    }

    @Test fun dedupesFilesInSeveralFolders() {
        val a = MediaFile("s1", "/links/Show.S01E01.mkv", size = 100)
        val b = MediaFile("s1", "/torrents/Show.S01/Show.S01E01.mkv", size = 100)
        val other = MediaFile("s1", "/torrents/Show.S01/Show.S01E02.mkv", size = 100)
        val otherServer = MediaFile("s2", "/links/Show.S01E01.mkv", size = 100)
        val differentSize = MediaFile("s1", "/torrents/Otra/Show.S01E01.mkv", size = 200)
        assertEquals(listOf(b, other, otherServer, differentSize), LibraryBuilder.dedupe(listOf(a, b, other, otherServer, differentSize)))
        // Si la copia de /links es la descargada, se conserva esa
        assertEquals(listOf(a), LibraryBuilder.dedupe(listOf(a, b)) { it == a })
        // El mismo servidor añadido dos veces: misma ruta en los dos
        val twin = b.copy(serverID = "s2")
        assertEquals(listOf(b), LibraryBuilder.dedupe(listOf(b, twin), serverKey = { "rd|user" }))
    }

    @Test fun groupsMovieParts() {
        val folder = "/torrents/Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px]"
        val files = (1..4).map { MediaFile("s", "$folder/comunidad${it}M1080.www.newpct.com.mkv") }
        val groups = LibraryBuilder().group(files)
        assertEquals(1, groups.size)
        assertEquals(MediaKind.MOVIE, groups.first().kind)
        assertEquals(4, groups.first().files.size)
    }
}

class WebDavTests {
    @Test fun parsesMultistatus() {
        val xml = """<?xml version="1.0" encoding="utf-8"?>
<D:multistatus xmlns:D="DAV:">
  <D:response><D:href>/torrents/</D:href><D:propstat><D:prop>
    <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
  <D:response><D:href>/torrents/My%20Movie%20(2020)/</D:href><D:propstat><D:prop>
    <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
  <D:response><D:href>https://dav.example.com/torrents/a%20b.mkv</D:href><D:propstat><D:prop>
    <D:resourcetype/><D:getcontentlength>12345</D:getcontentlength>
    <D:getlastmodified>Mon, 02 Jan 2023 10:00:00 GMT</D:getlastmodified></D:prop></D:propstat></D:response>
</D:multistatus>"""
        val items = PropfindParser.parse(xml)
        assertEquals(3, items.size)
        assertEquals("/torrents/My Movie (2020)/", items[1].path)
        assertTrue(items[1].isDirectory)
        assertEquals("/torrents/a b.mkv", items[2].path)
        assertEquals(12345L, items[2].size)
        assertNotNull(items[2].modified)
        assertFalse(items[2].isDirectory)
    }

    @Test fun buildsURLs() {
        val c = WebDavClient(ServerConfig(name = "RD", baseURL = "https://dav.example.com/base", username = "u"), "p@ss")
        assertEquals("https://dav.example.com/base/torrents/a%20b.mkv", c.url("/torrents/a b.mkv").toString())
        assertEquals("https://dav.example.com/base/torrents/x.mkv", c.url("/base/torrents/x.mkv").toString())
        assertEquals("https://u:p%40ss@dav.example.com/base/x.mkv", c.authenticatedURL("/x.mkv").toString())
        assertEquals("https://dav.example.com/base/torrents/", WebDavClient.url("https://dav.example.com/base".toHttpUrl(), "/torrents/").toString())
    }

    @Test fun decodesUtf8Percent() {
        assertEquals("/a ñ+b", WebDavClient.decodePercent("/a%20%C3%B1+b"))
    }
}

class CinemetaPickTests {
    @Test fun prefersExactTitleAndYear() {
        val results = listOf(
            CinemetaClient.SearchResult("tt1", "Dune", "1984"),
            CinemetaClient.SearchResult("tt2", "Dune", "2021"),
        )
        assertEquals("tt2", CinemetaClient.pickBest(results, "Dune", 2021)?.id)
    }
}

class SubtitleTests {
    @Test fun keepsOnlySpanishAndEnglish() {
        val json = """{"subtitles":[
          {"id":"1","url":"https://s/1","lang":"spa","subtitleFileName":"a.srt"},
          {"id":"2","url":"https://s/2","lang":"ces"},
          {"id":"3","url":"https://s/3","lang":"eng","movieReleaseName":"Movie.2020.1080p"},
          {"id":"4","url":"https://s/4","lang":"pob"},
          {"id":"1","url":"https://s/1","lang":"spa"}
        ]}"""
        val subs = SubtitleClient.parse(json)
        assertEquals(listOf("1", "3"), subs.map { it.id })
        assertEquals(SubtitleLanguage.SPANISH, subs[0].language)
        assertEquals("Movie.2020.1080p", subs[1].displayName)
    }
}
