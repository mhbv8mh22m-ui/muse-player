import XCTest

final class MuseTests: XCTestCase {
    func testSubscriptionDecodeAndKinds() throws {
        let json = """
        {"sites":[
          {"key":"a","name":"JSON源","type":1,"api":"https://example.com/api.php/provide/vod/"},
          {"key":"b","name":"JS源","type":3,"api":"./js/rule.js","ext":"./js/ext.json"},
          {"key":"c","name":"JAR源","type":3,"api":"csp_Demo"},
          {"key":"d","name":"XML源","type":0,"api":"https://example.com/xml"}
        ],"lives":[{"name":"直播","url":"https://example.com/live.m3u","type":0}]}
        """
        let config = try JSONDecoder().decode(TVBoxConfig.self, from: Data(json.utf8))
        XCTAssertEqual(config.sites.count, 4)
        XCTAssertEqual(config.lives.count, 1)
        XCTAssertEqual(config.sites[0].kind, .jsonCMS)
        XCTAssertEqual(config.sites[1].kind, .jsPlugin)
        XCTAssertEqual(config.sites[2].kind, .jarPlugin)
        XCTAssertEqual(config.sites[3].kind, .xmlCMS)
        let resolved = config.sites[1].resolved(against: URL(string: "https://example.com/sub/config.json"))
        XCTAssertEqual(resolved.api, "https://example.com/sub/js/rule.js")
    }

    func testMultiWarehouseDecode() throws {
        // 多仓：urls 里是带名字的单仓链接，相对链接按多仓地址解析。
        let json = """
        {"urls":[
          {"name":"仓库一","url":"https://example.com/a/tvbox.json"},
          {"name":"仓库二","url":"./b.json"},
          "https://example.com/c.json",
          {"name":"空链接","url":""}
        ]}
        """
        let config = try JSONDecoder().decode(TVBoxConfig.self, from: Data(json.utf8))
        XCTAssertTrue(config.isMultiWarehouse)
        XCTAssertFalse(config.isEmpty)
        XCTAssertEqual(config.urls.count, 3)
        XCTAssertEqual(config.urls[0].name, "仓库一")
        let base = URL(string: "https://example.com/multi/all.json")
        XCTAssertEqual(
            config.urls[1].resolvedURLString(against: base),
            "https://example.com/multi/b.json"
        )
        XCTAssertEqual(config.urls[2].url, "https://example.com/c.json")

        // 单仓没有 urls；空配置应被识别出来而不是静默导入 0 个源。
        let single = try JSONDecoder().decode(
            TVBoxConfig.self,
            from: Data(#"{"sites":[{"key":"a","name":"源","type":1,"api":"https://example.com/api"}]}"#.utf8)
        )
        XCTAssertFalse(single.isMultiWarehouse)
        let empty = try JSONDecoder().decode(TVBoxConfig.self, from: Data("{}".utf8))
        XCTAssertTrue(empty.isEmpty)
    }

    func testEpisodeGroups() {
        var item = VodItem(siteKey: "a", siteName: "源", vodId: "1", title: "测试")
        item.playFrom = "线路1$$$线路2"
        item.playURL = "第1集$https://example.com/1.m3u8#第2集$https://example.com/2.m3u8$$$第1集$https://example.com/a.m3u8"
        let groups = item.episodeGroups
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups[0].episodes.count, 2)
        XCTAssertEqual(groups[0].episodes[1].title, "第2集")
    }

    func testM3UParse() {
        let text = """
        #EXTM3U
        #EXTINF:-1 group-title="央视",CCTV-1
        https://example.com/cctv1.m3u8
        #EXTINF:-1 group-title="卫视",湖南卫视
        https://example.com/hunan.m3u8
        """
        let channels = PlaylistParser.parse(text)
        XCTAssertEqual(channels.count, 2)
        XCTAssertEqual(channels[0].name, "CCTV-1")
        XCTAssertEqual(channels[0].group, "央视")
    }
}

extension MuseTests {
    func testWebDAVParse() {
        let xml = """
        <?xml version="1.0"?><multistatus xmlns="DAV:">
        <response><href>/dav/</href><propstat><prop><displayname>dav</displayname><resourcetype><collection/></resourcetype></prop></propstat></response>
        <response><href>/dav/%E7%94%B5%E5%BD%B1/</href><propstat><prop><displayname>电影</displayname><resourcetype><collection/></resourcetype></prop></propstat></response>
        <response><href>/dav/movie.mp4</href><propstat><prop><displayname>movie.mp4</displayname><resourcetype/><getcontentlength>1048576</getcontentlength></prop></propstat></response>
        </multistatus>
        """
        let items = WebDAVParser.parse(Data(xml.utf8), requestPath: "/dav")
        XCTAssertEqual(items.count, 2)
        XCTAssertTrue(items[0].isDirectory)
        XCTAssertEqual(items[0].name, "电影")
        XCTAssertTrue(items[1].isVideo)
    }
}

extension MuseTests {
    func testXMLCMSParse() {
        let xml = """
        <?xml version="1.0"?><rss><class><ty id="1">电影</ty><ty id="2">剧集</ty></class>
        <list><video><id>42</id><name>测试片</name><type>动作</type><pic>https://example.com/p.jpg</pic>
        <year>2024</year><area>大陆</area><state>HD</state><des>简介</des>
        <dl><dd flag="线路1">第1集$https://example.com/1.m3u8#第2集$https://example.com/2.m3u8</dd></dl>
        </video></list></rss>
        """
        let response = XMLCMSParser.parse(Data(xml.utf8))
        XCTAssertEqual(response.categories.count, 2)
        XCTAssertEqual(response.list.count, 1)
        XCTAssertEqual(response.list[0].title, "测试片")
        XCTAssertEqual(response.list[0].playFrom, "线路1")
        XCTAssertTrue(response.list[0].playURL?.contains("2.m3u8") == true)
    }
}

extension MuseTests {
    func testSubtitleAndEPG() {
        let srt = "1\n00:00:01,000 --> 00:00:03,500\n你好世界\n\n2\n00:00:04.000 --> 00:00:06.000\n第二句"
        let cues = SubtitleParser.parse(srt)
        XCTAssertEqual(cues.count, 2)
        XCTAssertEqual(cues[0].text, "你好世界")
        XCTAssertEqual(cues[0].end, 3.5, accuracy: 0.01)

        let xml = """
        <tv><programme channel="cctv1" start="20261221080000 +0800" stop="20261221090000 +0800">
        <title>新闻</title></programme></tv>
        """
        let programs = EPGParser.parse(Data(xml.utf8))
        XCTAssertEqual(programs.count, 1)
        XCTAssertEqual(programs[0].title, "新闻")
    }
}

extension MuseTests {
    func testDanmakuParse() {
        let xml = "<i><d p=\"12.5,1,25,16777215\">前方高能</d><d p=\"3.0,1,25,16777215\">第一</d></i>"
        let items = DanmakuParser.parseXML(Data(xml.utf8))
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].text, "第一")
        let json = "[{\"time\": 5.0, \"text\": \"好看\"}]"
        XCTAssertEqual(DanmakuParser.parseJSON(Data(json.utf8)).first?.text, "好看")
    }
}


extension MuseTests {
    func testQRDriveHelpers() throws {
        // 阿里云盘 bizExt 解析
        let payload = ["pds_login_result": ["accessToken": "a", "refreshToken": "r",
                                            "defaultDriveId": "d1", "nickName": "小明"]]
        let bizExt = try JSONSerialization.data(withJSONObject: payload)
            .base64EncodedString()
        let result = QRDriveClient.parseAliyunBizExt(bizExt)
        XCTAssertEqual(result?["refreshToken"] as? String, "r")
        XCTAssertEqual(result?["defaultDriveId"] as? String, "d1")
        // Cookie 合并（__puus 滚动刷新）
        let merged = QRDriveClient.mergeCookie(
            "__pus=old; __puus=old2",
            setCookieHeader: "__puus=new2; Path=/; HttpOnly")
        XCTAssertTrue(merged.contains("__pus=old"))
        XCTAssertTrue(merged.contains("__puus=new2"))
        // 115 状态文案
        XCTAssertEqual(QRDriveClient.pan115StatusText(2), "登录成功")
        XCTAssertTrue(QRDriveClient.pan115StatusText(-1).contains("过期"))
        // 旧版 DriveRecord（无扫码字段）仍可解码
        let legacy = """
        [{"id":"00000000-0000-0000-0000-000000000001","name":"旧网盘",
          "kind":"AList","baseURL":"https://example.com","username":"",
          "password":"","token":""}]
        """
        let records = try JSONDecoder().decode([DriveRecord].self,
                                               from: Data(legacy.utf8))
        XCTAssertEqual(records.count, 1)
        XCTAssertNil(records[0].cookie)
    }
}

extension MuseTests {
    func testWifiOnlyCachePreference() {
        let key = CachePreferences.wifiOnlyKey
        let saved = UserDefaults.standard.object(forKey: key)
        defer {
            if let saved {
                UserDefaults.standard.set(saved, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertTrue(CachePreferences.wifiOnly, "默认应为仅 Wi-Fi 下缓存")
        CachePreferences.wifiOnly = false
        XCTAssertFalse(CachePreferences.wifiOnly)
        CachePreferences.wifiOnly = true
        XCTAssertTrue(CachePreferences.wifiOnly)
        XCTAssertFalse(CacheManager.formattedSize(0).isEmpty)
    }
}

extension MuseTests {
    func testMediaServerParsers() {
        let emby = MediaServerRecord(
            name: "家", kind: .jellyfin, baseURL: "192.168.1.10:8096/",
            token: "tok", userId: "u1")
        XCTAssertEqual(MediaServerClient.normalizedBase(emby.baseURL),
                       "http://192.168.1.10:8096")
        let auth = Data(#"{"AccessToken":"abc","User":{"Id":"u9"}}"#.utf8)
        XCTAssertEqual(MediaServerClient.parseEmbyAuth(auth).token, "abc")
        XCTAssertEqual(MediaServerClient.parseEmbyAuth(auth).userId, "u9")
        let items = Data("""
        {"Items":[
          {"Id":"1","Name":"电影库","Type":"CollectionFolder","IsFolder":true},
          {"Id":"2","Name":"某片","Type":"Movie","ProductionYear":2024},
          {"Id":"3","Name":"第一集","Type":"Episode","IndexNumber":1}
        ]}
        """.utf8)
        let parsed = MediaServerClient.parseEmbyItems(items, server: emby)
        XCTAssertEqual(parsed.count, 3)
        XCTAssertTrue(parsed[0].isFolder)
        XCTAssertFalse(parsed[1].isFolder)
        XCTAssertEqual(parsed[2].subtitle, "第 1 集")
        XCTAssertTrue(MediaServerClient.playURL(emby, item: parsed[1])
            .contains("/Videos/2/stream?static=true&api_key=tok"))

        let plex = MediaServerRecord(
            name: "P", kind: .plex, baseURL: "http://192.168.1.10:32400",
            token: "ptok")
        let xml = Data("""
        <MediaContainer>
          <Directory key="1" title="电影" type="movie"/>
          <Video ratingKey="99" title="某片" type="movie" year="2023" thumb="/library/metadata/99/thumb">
            <Media><Part key="/library/parts/5/file.mp4"/></Media>
          </Video>
        </MediaContainer>
        """.utf8)
        let plexItems = MediaServerClient.parsePlexXML(xml, server: plex)
        XCTAssertEqual(plexItems.count, 2)
        XCTAssertTrue(plexItems[0].isFolder)
        XCTAssertEqual(plexItems[0].id, "1")
        XCTAssertFalse(plexItems[1].isFolder)
        XCTAssertTrue(plexItems[1].playURL?.contains("/library/parts/5/file.mp4") == true)
        XCTAssertTrue(plexItems[1].playURL?.contains("X-Plex-Token=ptok") == true)
    }

    func testParentalLockPINHash() {
        XCTAssertEqual(ParentalLock.hash(pin: "1234"),
                       ParentalLock.hash(pin: "1234"))
        XCTAssertNotEqual(ParentalLock.hash(pin: "1234"),
                          ParentalLock.hash(pin: "4321"))
        XCTAssertEqual(ParentalLock.hash(pin: "1234").count, 64)
        XCTAssertFalse(ParentalLock.hash(pin: "1234").contains("1234"))
    }

    func testWatchStats() {
        var itemA = VodItem(siteKey: "s", siteName: "源A", vodId: "1", title: "甲")
        itemA.typeName = "动作"
        var itemB = VodItem(siteKey: "s", siteName: "源A", vodId: "2", title: "乙")
        itemB.typeName = "动作"
        let now = Date()
        let history = [
            HistoryEntry(item: itemA, episodeTitle: "第1集",
                         episodeURL: "u1", positionSeconds: 600,
                         updatedAt: now),
            HistoryEntry(item: itemA, episodeTitle: "第2集",
                         episodeURL: "u2", positionSeconds: 300,
                         updatedAt: now),
            HistoryEntry(item: itemB, episodeTitle: "正片",
                         episodeURL: "u3", positionSeconds: 3600,
                         updatedAt: now.addingTimeInterval(-30 * 86_400))
        ]
        let stats = WatchStats.compute(history: history, now: now)
        XCTAssertEqual(stats.distinctTitles, 2)
        XCTAssertEqual(stats.episodes, 3)
        XCTAssertEqual(stats.estimatedSeconds, 4500)
        XCTAssertEqual(stats.thisWeekTitles, 1)
        XCTAssertEqual(stats.topTypes.first?.name, "动作")
        XCTAssertEqual(stats.topTypes.first?.count, 3)
        XCTAssertEqual(WatchStats.durationText(90), "1 分钟")
    }

    func testEpisodeUpdatesAndRemoteParse() {
        // 首次记录只做基线；集数变多才算更新。
        XCTAssertTrue(EpisodeReminderService.updates(
            old: [:], new: ["a": 10]).isEmpty)
        XCTAssertEqual(EpisodeReminderService.updates(
            old: ["a": 10, "b": 5], new: ["a": 12, "b": 5]),
            ["a": 12])

        XCTAssertEqual(RemoteCommand.parse(path: "/cmd?action=play"), .play)
        XCTAssertEqual(RemoteCommand.parse(path: "/cmd?action=seek&value=-10"),
                       .seek(-10))
        XCTAssertEqual(RemoteCommand.parse(path: "/cmd?action=volume&value=2"),
                       .volume(1))
        XCTAssertNil(RemoteCommand.parse(path: "/cmd?action=seek"))
        XCTAssertNil(RemoteCommand.parse(path: "/other?action=play"))
        XCTAssertEqual(RemoteCommand.seek(10).path,
                       "/cmd?action=seek&value=10.0")
    }

    func testOpenSubtitlesParse() {
        let json = Data("""
        {"data":[{"attributes":{"release":"Movie.2024.WEB","language":"zh-cn",
          "download_count":42,"files":[{"file_id":777}]}},
                 {"attributes":{"release":"无文件","files":[]}}]}
        """.utf8)
        let results = OpenSubtitlesClient.parseSearchResults(json)
        XCTAssertEqual(results.count, 1)
        XCTAssertEqual(results[0].fileId, 777)
        XCTAssertEqual(results[0].language, "zh-cn")
    }
}
