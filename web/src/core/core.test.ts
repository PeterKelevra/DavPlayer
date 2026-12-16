// Mismos casos que Packages/DavCore/Tests/DavCoreTests/DavCoreTests.swift (y android/core).
// Ejecutar con `npm test` (node --test, sin dependencias).
import { test } from 'node:test'
import assert from 'node:assert/strict'
import { isSample, parseFile, parseName } from './filenameParser.ts'
import { dedupeFiles, groupFiles } from './libraryBuilder.ts'
import { pickBest } from './cinemeta.ts'
import { davURL, parsePropfind, WebDAVClient } from './webdav.ts'
import { parseSubtitles, subtitleDisplayName, subtitleLanguage, srtToVtt } from './subtitles.ts'
import { vlcURL } from './misc.ts'
import { fileID, overrideFileKey, overrideGroupKey, type MatchOverride, type MediaFile } from './models.ts'

const file = (path: string, serverID = 's1'): MediaFile => ({ serverID, path })

test('película con año', () => {
  const p = parseName('The.Matrix.1999.1080p.BluRay.x264-GRP.mkv')
  assert.equal(p.title, 'The Matrix')
  assert.equal(p.year, 1999)
  assert.equal(p.episode, undefined)
  assert.equal(p.quality, '1080p')
})

test('película con título numérico', () => {
  const p = parseName('2001.A.Space.Odyssey.1968.2160p.UHD.mkv')
  assert.equal(p.title, '2001 A Space Odyssey')
  assert.equal(p.year, 1968)
  assert.equal(p.quality, '2160p')
})

test('año entre paréntesis', () => {
  const p = parseName('Dune Part Two (2024) [2160p HDR].mkv')
  assert.equal(p.title, 'Dune Part Two')
  assert.equal(p.year, 2024)
})

test('episodio SxxExx', () => {
  const p = parseName('Game.of.Thrones.S01E02.720p.HDTV.mkv')
  assert.equal(p.title, 'Game of Thrones')
  assert.equal(p.season, 1)
  assert.equal(p.episode, 2)
})

test('episodio con año en el título', () => {
  const p = parseName('Doctor.Who.2005.S03E10.Blink.mkv')
  assert.equal(p.title, 'Doctor Who')
  assert.equal(p.year, 2005)
  assert.equal(p.season, 3)
  assert.equal(p.episode, 10)
})

test('episodio 1x02', () => {
  const p = parseName('Friends 1x02 The One with the Sonogram.avi')
  assert.equal(p.title, 'Friends')
  assert.equal(p.season, 1)
  assert.equal(p.episode, 2)
})

test('formato español Cap.205', () => {
  const p = parseName('[www.example.com] La Casa de Papel - Temporada 2 [HDTV][Cap.205][Castellano].mkv')
  assert.equal(p.title, 'La Casa de Papel')
  assert.equal(p.season, 2)
  assert.equal(p.episode, 5)
})

test('pack de temporada: el título sale de la carpeta', () => {
  const p = parseFile(file('/torrents/Breaking.Bad.S02.1080p.BluRay/03.mkv'))
  assert.equal(p.title, 'Breaking Bad')
  assert.equal(p.season, 2)
})

test('la carpeta da el año de la película', () => {
  const p = parseFile(file('/torrents/Inception (2010) 1080p/inception.mkv'))
  assert.equal(p.title, 'inception')
  assert.equal(p.year, 2010)
})

test('quita dominios y la etiqueta BD', () => {
  const p = parseName('Paddington 2 BD1080.www.descargas2020.com.mkv')
  assert.equal(p.title, 'Paddington 2')
  assert.equal(p.quality, '1080p')
  assert.equal(p.part, undefined)
})

test('número de parte pegado', () => {
  const p = parseName('comunidad1M1080.www.newpct.com.mkv')
  assert.equal(p.title, 'comunidad')
  assert.equal(p.part, 1)
  assert.equal(p.quality, '1080p')
})

test('marcadores explícitos de parte', () => {
  assert.equal(parseName('Avatar.2009.CD2.avi').part, 2)
  assert.equal(parseName('Avatar.2009.CD2.avi').title, 'Avatar')
  assert.equal(parseName('Lawrence.of.Arabia.1962.Disc1.mkv').part, 1)
  // "Part 1" es parte del título real, no un marcador de parte.
  assert.equal(
    parseName('Harry.Potter.and.the.Deathly.Hallows.Part.1.2010.1080p.mkv').title,
    'Harry Potter and the Deathly Hallows Part 1',
  )
})

test('etiquetas de release españolas en la carpeta', () => {
  const p = parseName('Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px][AC3 5.1-DTS 5.1-Castellano]')
  assert.equal(p.title, 'Tetralogia El Señor de los Anillos')
  assert.equal(p.quality, '1080p')
})

test('se saltan los samples', () => {
  assert.ok(isSample('movie-sample.mkv'))
  assert.ok(!isSample('The.Simpsons.S01E01.mkv'))
})

test('agrupa episodios en una serie', () => {
  const groups = groupFiles([file('/t/Show.S01E01.mkv'), file('/t/Show.S01E02.mkv'), file('/t/Movie.2020.mkv')])
  assert.equal(groups.length, 2)
  assert.equal(groups.find((g) => g.kind === 'series')?.files.length, 2)
})

test('los mapeos manuales reagrupan y renombran', () => {
  const parts = [1, 2].map((n) => file(`/t/x/comunidad${n}M1080.mkv`))
  const newEpisode = file('/t/Show.S01E03.mkv')
  const ov: MatchOverride = { title: 'The Fellowship of the Ring', year: 2001, kind: 'movie', imdbID: 'tt0120737', updatedAt: 0 }
  const showOv: MatchOverride = { title: 'Real Show', kind: 'series', updatedAt: 0 }
  const overrides: Record<string, MatchOverride> = {}
  for (const p of parts) overrides[overrideFileKey(fileID(p))] = ov
  overrides[overrideGroupKey('series|show')] = showOv // por nombre detectado
  const groups = groupFiles([...parts, newEpisode], overrides)
  assert.equal(groups.length, 2)
  const movie = groups.find((g) => g.kind === 'movie')
  assert.equal(movie?.title, 'The Fellowship of the Ring')
  assert.equal(movie?.files.length, 2)
  assert.equal(movie?.override?.imdbID, 'tt0120737')
  const show = groups.find((g) => g.kind === 'series')
  assert.equal(show?.title, 'Real Show')
  assert.deepEqual([...show!.naturalKeys], ['series|show'])
})

test('quita ficheros repetidos en varias carpetas (Real-Debrid /links)', () => {
  const a = { serverID: 's1', path: '/links/Show.S01E01.mkv', size: 100 }
  const b = { serverID: 's1', path: '/torrents/Show.S01/Show.S01E01.mkv', size: 100 }
  const other = { serverID: 's1', path: '/torrents/Show.S01/Show.S01E01.mkv'.replace('E01', 'E02'), size: 100 }
  const otherServer = { serverID: 's2', path: '/links/Show.S01E01.mkv', size: 100 }
  const differentSize = { serverID: 's1', path: '/torrents/Otra/Show.S01E01.mkv', size: 200 }
  assert.deepEqual(dedupeFiles([a, b, other, otherServer, differentSize]), [b, other, otherServer, differentSize])
  // Si la copia de /links es la descargada, se conserva esa
  assert.deepEqual(dedupeFiles([a, b], (f) => f === a), [a])
  // El mismo servidor añadido dos veces: misma ruta en los dos
  const twin = { serverID: 's2', path: b.path, size: 100 }
  assert.deepEqual(dedupeFiles([b, twin], () => false, () => 'rd|user'), [b])
})

test('agrupa las partes de una película', () => {
  const folder = '/torrents/Tetralogia El Señor de los Anillos V.Extendida [MicroHD][1080 px]'
  const groups = groupFiles([1, 2, 3, 4].map((n) => file(`${folder}/comunidad${n}M1080.www.newpct.com.mkv`)))
  assert.equal(groups.length, 1)
  assert.equal(groups[0].kind, 'movie')
  assert.equal(groups[0].files.length, 4)
})

test('interpreta un multistatus', () => {
  const xml = `<?xml version="1.0" encoding="utf-8"?>
  <D:multistatus xmlns:D="DAV:">
    <D:response><D:href>/torrents/</D:href><D:propstat><D:prop>
      <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
    <D:response><D:href>/torrents/My%20Movie%20(2020)/</D:href><D:propstat><D:prop>
      <D:resourcetype><D:collection/></D:resourcetype></D:prop></D:propstat></D:response>
    <D:response><D:href>https://dav.example.com/torrents/a%20b.mkv</D:href><D:propstat><D:prop>
      <D:resourcetype/><D:getcontentlength>12345</D:getcontentlength>
      <D:getlastmodified>Mon, 02 Jan 2023 10:00:00 GMT</D:getlastmodified></D:prop></D:propstat></D:response>
  </D:multistatus>`
  const items = parsePropfind(xml)
  assert.equal(items.length, 3)
  assert.equal(items[1].path, '/torrents/My Movie (2020)/')
  assert.ok(items[1].isDirectory)
  assert.equal(items[2].path, '/torrents/a b.mkv')
  assert.equal(items[2].size, 12345)
  assert.ok(items[2].modified !== undefined)
  assert.ok(!items[2].isDirectory)
})

test('multistatus sin prefijo y con entidades', () => {
  const xml = `<multistatus xmlns="DAV:"><response><href>/a/Tom &amp; Jerry.mkv</href><propstat><prop>
    <resourcetype></resourcetype><getcontentlength>7</getcontentlength></prop></propstat></response></multistatus>`
  const [item] = parsePropfind(xml)
  assert.equal(item.path, '/a/Tom & Jerry.mkv')
  assert.equal(item.size, 7)
  assert.ok(!item.isDirectory)
})

test('construye URLs', () => {
  const c = new WebDAVClient({ id: 's', name: 'RD', baseURL: 'https://dav.example.com/base', username: 'u', rootPaths: ['/'] }, 'p@ss')
  assert.equal(c.url('/torrents/a b.mkv'), 'https://dav.example.com/base/torrents/a%20b.mkv')
  assert.equal(c.url('/base/torrents/x.mkv'), 'https://dav.example.com/base/torrents/x.mkv')
  assert.equal(c.authenticatedURL('/x.mkv'), 'https://u:p%40ss@dav.example.com/base/x.mkv')
  assert.equal(davURL('https://dav.real-debrid.com', '/torrents/Año #1.mkv'), 'https://dav.real-debrid.com/torrents/A%C3%B1o%20%231.mkv')
  const proxied = new WebDAVClient({ id: 's', name: 'RD', baseURL: 'https://dav.example.com', username: 'u', rootPaths: ['/'] }, 'p', 'https://proxy.dev/')
  assert.equal(proxied.requestURL('/a b.mkv'), 'https://proxy.dev/dav?u=https%3A%2F%2Fdav.example.com%2Fa%2520b.mkv')
  assert.equal(c.authorizationHeader, 'Basic ' + Buffer.from('u:p@ss').toString('base64'))
})

test('URL de VLC', () => {
  assert.equal(vlcURL('https://h/a%20b.mkv'), 'vlc-x-callback://x-callback-url/stream?url=https%3A%2F%2Fh%2Fa%2520b%2Emkv')
})

test('prefiere título y año exactos', () => {
  const results = [
    { id: 'tt1', name: 'Dune', releaseInfo: '1984', type: 'movie' },
    { id: 'tt2', name: 'Dune', releaseInfo: '2021', type: 'movie' },
  ]
  assert.equal(pickBest(results, 'Dune', 2021)?.id, 'tt2')
})

test('solo subtítulos en español e inglés', () => {
  const json = `{"subtitles":[
    {"id":"1","url":"https://s/1","lang":"spa","subtitleFileName":"a.srt"},
    {"id":"2","url":"https://s/2","lang":"ces"},
    {"id":"3","url":"https://s/3","lang":"eng","movieReleaseName":"Movie.2020.1080p"},
    {"id":"4","url":"https://s/4","lang":"pob"},
    {"id":"1","url":"https://s/1","lang":"spa"}
  ]}`
  const subs = parseSubtitles(json)
  assert.deepEqual(subs.map((s) => s.id), ['1', '3'])
  assert.equal(subtitleLanguage(subs[0].lang), 'spanish')
  assert.equal(subtitleDisplayName(subs[1]), 'Movie.2020.1080p')
})

test('SRT a WebVTT', () => {
  assert.equal(srtToVtt('﻿1\r\n00:00:01,500 --> 00:00:02,000\r\nHola\r\n'), 'WEBVTT\n\n1\n00:00:01.500 --> 00:00:02.000\nHola\n')
})
