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

    func testOnboardingPages() {
        XCTAssertEqual(Onboarding.pages.count, 4)
        XCTAssertFalse(Onboarding.isLast(0))
        XCTAssertTrue(Onboarding.isLast(Onboarding.pages.count - 1))
        XCTAssertEqual(Onboarding.pages.last?.title, "准备好了")
    }
}

extension MuseTests {
    // MARK: 内置助手本地意图解析（无 Key）

    func testAssistantIntentSearchAndPlay() {
        XCTAssertEqual(AssistantBrain.parse("搜一下流浪地球"), .search("流浪地球"))
        XCTAssertEqual(AssistantBrain.parse("找找《繁花》"), .search("繁花"))
        XCTAssertEqual(AssistantBrain.parse("我想看流浪地球"), .search("流浪地球"))
        XCTAssertEqual(AssistantBrain.parse("播放繁花"), .playSearch("繁花"))
        XCTAssertEqual(AssistantBrain.parse("流浪地球好看吗"), .search("流浪地球"))
        XCTAssertEqual(AssistantBrain.parse("有没有庆余年"), .search("庆余年"))
    }

    func testAssistantIntentRecommendMoodAndGenre() {
        XCTAssertEqual(AssistantBrain.parse("想哭一场"),
                       .recommend(mood: .tearjerker, genre: nil))
        XCTAssertEqual(AssistantBrain.parse("想笑一下"),
                       .recommend(mood: .laugh, genre: nil))
        XCTAssertEqual(AssistantBrain.parse("深夜看点安静的"),
                       .recommend(mood: .lateNight, genre: nil))
        XCTAssertEqual(AssistantBrain.parse("推荐一部科幻"),
                       .recommend(mood: nil, genre: "科幻"))
        XCTAssertEqual(AssistantBrain.parse("想看喜剧"),
                       .recommend(mood: nil, genre: "喜剧"))
        XCTAssertEqual(AssistantBrain.parse("心情不好"),
                       .recommend(mood: .relax, genre: nil))
        XCTAssertEqual(AssistantBrain.parse("推荐点什么"),
                       .recommend(mood: nil, genre: nil))
        XCTAssertEqual(AssistantBrain.parse("有什么热门"), .hot)
        XCTAssertEqual(AssistantBrain.parse("继续看上次的"), .continueWatching)
    }

    func testAssistantIntentMemoryAndFavorites() {
        XCTAssertEqual(AssistantBrain.parse("记住我喜欢科幻"), .remember("喜欢科幻"))
        XCTAssertEqual(AssistantBrain.parse("我不喜欢恐怖片"), .remember("不喜欢恐怖"))
        XCTAssertEqual(AssistantBrain.parse("别推荐烂片"), .remember("不喜欢烂片"))
        XCTAssertEqual(AssistantBrain.parse("忘掉偏好"), .forgetAll)
        XCTAssertEqual(AssistantBrain.parse("忘掉科幻"), .forget("科幻"))
        XCTAssertEqual(AssistantBrain.parse("你记得我什么"), .recallMemory)
        XCTAssertEqual(AssistantBrain.parse("我的收藏"), .listFavorites)
        XCTAssertEqual(AssistantBrain.parse("收藏流浪地球"), .addFavorite("流浪地球"))
        XCTAssertEqual(AssistantBrain.parse("加入收藏"), .addFavorite(nil))
        XCTAssertEqual(AssistantBrain.parse("把繁花移出收藏"), .removeFavorite("繁花"))
        XCTAssertEqual(AssistantBrain.parse("取消收藏繁花"), .removeFavorite("繁花"))
        XCTAssertEqual(AssistantBrain.parse("最近看过什么"), .listHistory)
        XCTAssertEqual(AssistantBrain.parse("清空历史"), .clearHistory)
    }

    func testAssistantIntentPlaybackControl() {
        XCTAssertEqual(AssistantBrain.parse("暂停"), .playback(.pause))
        XCTAssertEqual(AssistantBrain.parse("下一集"), .playback(.nextEpisode))
        XCTAssertEqual(AssistantBrain.parse("上一集"), .playback(.previousEpisode))
        XCTAssertEqual(AssistantBrain.parse("快进30秒"), .playback(.seek(30)))
        XCTAssertEqual(AssistantBrain.parse("快退一分钟"), .playback(.seek(-60)))
        XCTAssertEqual(AssistantBrain.parse("快进"), .playback(.seek(10)))
        XCTAssertEqual(AssistantBrain.parse("1.5倍速"), .playback(.rate(1.5)))
        XCTAssertEqual(AssistantBrain.parse("两倍速"), .playback(.rate(2.0)))
        XCTAssertEqual(AssistantBrain.parse("正常速度"), .playback(.rate(1.0)))
        XCTAssertEqual(AssistantBrain.parse("快一点"), .rateStep(0.25))
        XCTAssertEqual(AssistantBrain.parse("静音"), .playback(.mute(true)))
        XCTAssertEqual(AssistantBrain.parse("打开字幕"), .playback(.openSubtitles))
        XCTAssertEqual(AssistantBrain.parse("换音轨"), .playback(.openAudioTracks))
        // 「继续」看上下文：播放中=恢复播放，没播=续播上次。
        XCTAssertEqual(AssistantBrain.parse("继续", isPlayingNow: true),
                       .playback(.resume))
        XCTAssertEqual(AssistantBrain.parse("继续", isPlayingNow: false),
                       .continueWatching)
    }

    func testAssistantIntentFollowUpNeedsContext() {
        XCTAssertEqual(AssistantBrain.parse("这个怎么样", hasContext: true),
                       .followUp(.describe))
        XCTAssertEqual(AssistantBrain.parse("换一个", hasContext: true),
                       .followUp(.another))
        XCTAssertEqual(AssistantBrain.parse("就看这个", hasContext: true),
                       .followUp(.playThis))
        XCTAssertEqual(AssistantBrain.parse("收藏这个", hasContext: true),
                       .followUp(.favoriteThis))
        // 没有上下文时不瞎猜指代。
        XCTAssertEqual(AssistantBrain.parse("这个怎么样", hasContext: false),
                       .unknown)
        XCTAssertEqual(AssistantBrain.parse("退出陪看"), .companion(false))
        XCTAssertEqual(AssistantBrain.parse("陪我看"), .companion(true))
        XCTAssertEqual(AssistantBrain.parse("你能做什么"), .help)
        XCTAssertEqual(AssistantBrain.parse("你是谁"), .whoAreYou)
        XCTAssertEqual(AssistantBrain.parse("随便聊聊量子力学吧"), .unknown)
    }

    func testAssistantMemoryAddForgetAndTaste() {
        var memory = AssistantMemory.adding("喜欢科幻", to: "")
        memory = AssistantMemory.adding("不喜欢恐怖", to: memory)
        XCTAssertEqual(AssistantMemory.likes(memory), ["科幻"])
        XCTAssertEqual(AssistantMemory.dislikes(memory), ["恐怖"])
        // 同主题新说法覆盖旧的。
        memory = AssistantMemory.adding("不喜欢科幻", to: memory)
        XCTAssertEqual(AssistantMemory.likes(memory), [])
        XCTAssertTrue(AssistantMemory.dislikes(memory).contains("科幻"))
        let forgotten = AssistantMemory.forgetting("科幻", from: memory)
        XCTAssertEqual(forgotten.removed, 1)
        XCTAssertFalse(forgotten.raw.contains("科幻"))

        var fav = VodItem(siteKey: "a", siteName: "源", vodId: "1", title: "甲")
        fav.typeName = "科幻/动作"
        var fav2 = VodItem(siteKey: "a", siteName: "源", vodId: "2", title: "乙")
        fav2.typeName = "科幻"
        let taste = AssistantMemory.tasteProfile(
            favorites: [fav, fav2], history: [])
        XCTAssertEqual(taste.first?.genre, "科幻")
    }

    func testAssistantRecommenderHonestRanking() {
        func item(_ title: String, _ type: String, score: String? = nil)
            -> VodItem {
            var value = VodItem(siteKey: "a", siteName: "源",
                                vodId: title, title: title)
            value.typeName = type
            value.score = score
            return value
        }
        let candidates = [item("喜剧片", "喜剧", score: "8.0"),
                          item("恐怖片", "恐怖", score: "9.0"),
                          item("科幻片", "科幻", score: "8.5")]
        // 想笑 + 不喜欢恐怖：喜剧居首，恐怖被排除。
        let ranked = AssistantRecommender.rank(
            candidates: candidates, mood: .laugh, genre: nil,
            memoryRaw: "喜欢科幻；不喜欢恐怖",
            watchedTitles: [], favoriteTitles: [], seed: 1)
        XCTAssertEqual(ranked.first?.item.title, "喜剧片")
        XCTAssertFalse(ranked.contains { $0.item.title == "恐怖片" })
        XCTAssertTrue(ranked.first?.reasons.isEmpty == false)
        // 看过的降权，不重复推。
        let rewatch = AssistantRecommender.rank(
            candidates: candidates, mood: nil, genre: "科幻",
            memoryRaw: "", watchedTitles: ["科幻片"],
            favoriteTitles: [], seed: 1)
        XCTAssertNotEqual(rewatch.first?.item.title, "科幻片")
        // 介绍只用元数据，没简介不编剧情。
        let text = AssistantRecommender.describe(candidates[0],
                                                 isFavorite: false)
        XCTAssertTrue(text.contains("喜剧片"))
        XCTAssertTrue(text.contains("不编剧情"))
    }

    func testCompanionEmotionAndGreeting() {
        XCTAssertEqual(MuseEmotion.companion(progress: 0.05,
                                             isPlaying: true, hour: 20),
                       .excited)
        XCTAssertEqual(MuseEmotion.companion(progress: 0.6,
                                             isPlaying: true, hour: 20),
                       .tense)
        XCTAssertEqual(MuseEmotion.companion(progress: 0.95,
                                             isPlaying: true, hour: 20),
                       .reluctant)
        XCTAssertEqual(MuseEmotion.companion(progress: 0.5,
                                             isPlaying: false, hour: 20),
                       .waiting)
        XCTAssertEqual(MuseEmotion.companion(progress: 0.5,
                                             isPlaying: true, hour: 23),
                       .sleepy)
        // 情绪与形象联动：紧张=工作，兴奋=玩耍，等待=发呆。
        XCTAssertEqual(MuseEmotion.tense.mood, .working)
        XCTAssertEqual(MuseEmotion.excited.mood, .playing)
        XCTAssertEqual(MuseEmotion.waiting.mood, .idle)
        let greeting = AssistantPhrases.greeting(
            hour: 20, lastTitle: "繁花", lastEpisode: "第3集", seed: 1)
        XCTAssertTrue(greeting.contains("刘杰"))
        XCTAssertTrue(greeting.contains("繁花"))
        let late = AssistantPhrases.greeting(
            hour: 1, lastTitle: nil, lastEpisode: nil, seed: 1)
        XCTAssertTrue(late.contains("休息") || late.contains("睡"))
    }
}

extension MuseTests {
    func testCloudSyncScopeExcludesSensitiveData() {
        // 真同步：收藏/历史/收藏频道 + 偏好 + 助手记忆。
        XCTAssertEqual(Set(CloudSyncManager.storeKeys),
                       ["favorites", "history", "favoriteChannels"])
        XCTAssertTrue(CloudSyncManager.preferenceKeys.contains("aiMemory"))
        XCTAssertTrue(CloudSyncManager.preferenceKeys.contains("companionMode"))
        // 不同步：订阅/账号/密钥/PIN 等敏感数据绝不能进同步清单。
        let all = CloudSyncManager.storeKeys
            + CloudSyncManager.preferenceKeys
        for sensitive in ["subscriptions", "playlists", "drives",
                          "mediaServers", "aiKey", "tmdbKey",
                          "openSubtitlesKey", "aiEndpoint"] {
            XCTAssertFalse(all.contains(sensitive),
                           "\(sensitive) 不应同步")
        }
        XCTAssertLessThan(CloudSyncManager.maxValueBytes, 1_000_000)
    }
}

extension MuseTests {
    func testAssistantNameAndWakeWord() {
        // 默认名 Muse One，空/空白回落默认，过长截断。
        XCTAssertEqual(AssistantIdentity.defaultName, "Muse One")
        XCTAssertEqual(AssistantIdentity.sanitize(""), "Muse One")
        XCTAssertEqual(AssistantIdentity.sanitize("  小慕  "), "小慕")
        XCTAssertEqual(AssistantIdentity.sanitize("一二三四五六七八九十甲乙丙丁").count, 12)
        // 喊默认名唤醒，可带指令。
        XCTAssertEqual(AssistantIdentity.wakeCommand(
            in: "Muse One", name: "Muse One"), "")
        XCTAssertEqual(AssistantIdentity.wakeCommand(
            in: "嘿 Muse One，暂停", name: "Muse One"), "暂停")
        XCTAssertEqual(AssistantIdentity.wakeCommand(
            in: "MuseOne下一集", name: "Muse One"), "下一集")
        // 改名后喊新名字；原名仍可喊醒。
        XCTAssertEqual(AssistantIdentity.wakeCommand(
            in: "小慕，想笑一下", name: "小慕"), "想笑一下")
        XCTAssertEqual(AssistantIdentity.wakeCommand(
            in: "Muse One", name: "小慕"), "")
        // 没喊名字不误触发。
        XCTAssertNil(AssistantIdentity.wakeCommand(
            in: "暂停一下", name: "小慕"))
        XCTAssertNil(AssistantIdentity.wakeCommand(
            in: "这部电影真好看", name: "Muse One"))
    }
}

extension MuseTests {
    func testAIModelPresets() {
        XCTAssertEqual(AIModelPreset.recommended.id, "deepseek")
        XCTAssertEqual(AIModelPreset.recommended.endpoint,
                       "https://api.deepseek.com/chat/completions")
        XCTAssertEqual(AIModelPreset.all.count, 4)
        for preset in AIModelPreset.all {
            XCTAssertTrue(preset.endpoint.hasPrefix("https://"))
            XCTAssertFalse(preset.model.isEmpty)
            XCTAssertEqual(AIModelPreset.matching(
                endpoint: preset.endpoint, model: preset.model), preset)
        }
        XCTAssertNil(AIModelPreset.matching(
            endpoint: "https://example.com/v1/chat/completions",
            model: "custom"))
    }
}

extension MuseTests {
    // MARK: 2.0 开发版

    func testTwoSmartKernel() {
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.mkv").choice, .vlc)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/live.m3u8",
            isLiveHint: true).choice, .system)
        XCTAssertTrue(SmartKernel.decide(
            urlString: "https://x.test/live.m3u8",
            isLiveHint: true).reason.contains("直播"))
        XCTAssertEqual(SmartKernel.decide(
            urlString: "rtsp://x.test/stream").choice, .vlc)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.mp4").choice, .system)
        // 手动指定优先并说明。
        let manual = SmartKernel.decide(
            urlString: "https://x.test/a.mp4", preference: "vlc")
        XCTAssertEqual(manual.choice, .vlc)
        XCTAssertTrue(manual.reason.contains("手动"))
        XCTAssertTrue(PlaybackKernel.needsVLC(
            urlString: "https://x.test/a.avi"))
        XCTAssertFalse(PlaybackKernel.needsVLC(
            urlString: "https://x.test/a.m3u8?token=1"))
    }

    func testTwoBufferStallAndPreload() {
        XCTAssertGreaterThan(
            PlaybackBufferPolicy.policy(isLive: false)
                .forwardBufferSeconds,
            PlaybackBufferPolicy.policy(isLive: true)
                .forwardBufferSeconds)
        let now = Date()
        XCTAssertEqual(StallAdvisor.advice(stallTimes: [now], now: now),
                       .none)
        XCTAssertEqual(StallAdvisor.advice(
            stallTimes: [now, now], now: now), .lowerBitrate)
        XCTAssertEqual(StallAdvisor.advice(
            stallTimes: [now, now, now, now], now: now), .suggestSwitch)
        XCTAssertTrue(NextEpisodePreloader.shouldPreload(
            position: 1700, duration: 1800,
            nextURLString: "https://x.test/ep2.m3u8"))
        XCTAssertFalse(NextEpisodePreloader.shouldPreload(
            position: 100, duration: 1800,
            nextURLString: "https://x.test/ep2.m3u8"))
        XCTAssertFalse(NextEpisodePreloader.shouldPreload(
            position: 1700, duration: 1800,
            nextURLString: "https://x.test/watch?id=2"))
    }

    func testTwoGroupPlanParse() {
        let plan = GroupPlanRequest.parse("四个人朋友聚会，两个小时，想笑一下")
        XCTAssertEqual(plan?.people, 4)
        XCTAssertEqual(plan?.minutes, 120)
        XCTAssertEqual(plan?.mood, .laugh)
        let family = GroupPlanRequest.parse("一家人一个半小时看点轻松的")
        XCTAssertEqual(family?.people, 3)
        XCTAssertEqual(family?.minutes, 90)
        XCTAssertNil(GroupPlanRequest.parse("推荐一部科幻"))
        XCTAssertEqual(AssistantBrain.parse("今晚看什么"), .tonightPick)
        if case .groupPlan = AssistantBrain.parse("两个人约会看部浪漫的") {
        } else {
            XCTFail("两个人约会应解析为组局")
        }
    }

    func testTwoSpoilerGuard() {
        XCTAssertTrue(SpoilerGuard.isPlotQuestion("结局是什么，别剧透"))
        XCTAssertTrue(SpoilerGuard.asksFuture("凶手是谁"))
        XCTAssertFalse(SpoilerGuard.isPlotQuestion("暂停"))
        XCTAssertEqual(WatchProgressContext.episodeNumber(in: "第12集"), 12)
        XCTAssertEqual(WatchProgressContext.episodeNumber(in: "EP3"), 3)
        let context = WatchProgressContext(
            title: "繁花", episodeTitle: "第3集", episodeNumber: 3,
            positionSeconds: 600)
        let reply = SpoilerGuard.localReply(
            question: "结局是什么", context: context, item: nil)
        XCTAssertTrue(reply.contains("第3集"))
        XCTAssertTrue(reply.contains("不说"))
        let constraint = SpoilerGuard.promptConstraint(context: context)
        XCTAssertTrue(constraint.contains("严禁透露"))
        XCTAssertTrue(constraint.contains("第3集"))
        if case .spoilerQuestion = AssistantBrain.parse("前情回顾") {
        } else {
            XCTFail("前情回顾应解析为防剧透问答")
        }
    }

    func testTwoMemoryAndTonightPick() {
        XCTAssertEqual(AssistantBrain.parse("以后多推荐科幻"),
                       .remember("喜欢科幻"))
        XCTAssertEqual(AssistantBrain.parse("少推荐恐怖片"),
                       .remember("不喜欢恐怖"))
        XCTAssertEqual(AssistantBrain.parse("我最近迷悬疑"),
                       .remember("喜欢悬疑"))
        func item(_ title: String, _ type: String) -> VodItem {
            var value = VodItem(siteKey: "a", siteName: "源",
                                vodId: title, title: title)
            value.typeName = type
            return value
        }
        let pick = TonightPick.choose(
            candidates: [item("喜剧片", "喜剧"), item("科幻片", "科幻")],
            memoryRaw: "喜欢科幻", watchedTitles: [],
            favoriteTitles: [], tasteGenres: ["科幻"], seed: 1)
        XCTAssertEqual(pick?.item.title, "科幻片")
        XCTAssertTrue(pick?.reasons.contains {
            $0.contains("喜欢科幻")
        } == true)
        // 海报兜底色稳定且随片名变化。
        XCTAssertEqual(PosterRGB.fallback(forTitle: "繁花"),
                       PosterRGB.fallback(forTitle: "繁花"))
    }
}

extension MuseTests {
    // MARK: 性能层（搜索限流/去重/早退、字幕二分、海报降采样）

    private func perfSite(_ key: String) -> Site {
        Site(key: key, name: key, type: 1,
             api: "https://example.com/\(key)")
    }

    @MainActor
    func testSearchEngineDedupesAndCapsConcurrency() async {
        let sites = (0..<12).map { perfSite("s\($0)") }
        let probe = ConcurrencyProbe()
        let results = await SearchEngine.search(
            sites: sites, keyword: "片", deadlineSeconds: 10,
            fetcher: { site, _ in
                await probe.enter()
                try? await Task.sleep(for: .milliseconds(30))
                await probe.leave()
                // 每源都返回同一条 + 一条独有，验证增量去重。
                return [
                    VodItem(siteKey: "dup", siteName: site.name,
                            vodId: "1", title: "片"),
                    VodItem(siteKey: site.key, siteName: site.name,
                            vodId: "2", title: "片 \(site.key)"),
                ]
            })
        XCTAssertEqual(results.count, 13)
        let peak = await probe.peak
        XCTAssertLessThanOrEqual(peak, SearchEngine.maxConcurrent)
    }

    @MainActor
    func testSearchEngineEarlyExactExit() async {
        let sites = (0..<10).map { perfSite("e\($0)") }
        let started = Date()
        let results = await SearchEngine.search(
            sites: sites, keyword: "目标", deadlineSeconds: 30,
            earlyExactCount: 2,
            fetcher: { site, _ in
                // 慢源 5 秒，快源立刻给精确命中：应早退不等慢源。
                if site.key.hasSuffix("9") {
                    try? await Task.sleep(for: .seconds(5))
                    return []
                }
                return [VodItem(siteKey: site.key, siteName: site.name,
                                vodId: "1", title: "目标")]
            })
        XCTAssertGreaterThanOrEqual(
            results.filter { $0.title == "目标" }.count, 2)
        XCTAssertLessThan(Date().timeIntervalSince(started), 4)
    }

    func testSearchRankedExactFirstAndPerTitleCap() {
        let items = [
            VodItem(siteKey: "a", siteName: "a", vodId: "1", title: "别名片"),
            VodItem(siteKey: "b", siteName: "b", vodId: "2", title: "片"),
            VodItem(siteKey: "c", siteName: "c", vodId: "3", title: "片"),
            VodItem(siteKey: "d", siteName: "d", vodId: "4", title: "片"),
        ]
        let ranked = SearchEngine.ranked(items, keyword: "片")
        XCTAssertEqual(ranked.first?.title, "片")
        XCTAssertEqual(ranked.filter { $0.title == "片" }.count, 2)
    }

    func testCueLookupBinarySearch() {
        let cues = (0..<1000).map {
            (start: Double($0 * 3), end: Double($0 * 3 + 2),
             text: "句\($0)")
        }
        XCTAssertEqual(
            CueLookup.text(in: cues, at: 1501, start: \.start,
                           end: \.end, text: \.text), "句500")
        XCTAssertEqual(
            CueLookup.text(in: cues, at: 1502.5, start: \.start,
                           end: \.end, text: \.text), "")
        XCTAssertEqual(
            CueLookup.text(in: cues, at: -1, start: \.start,
                           end: \.end, text: \.text), "")
    }

    func testPosterDownsampleRejectsGarbage() {
        XCTAssertNil(PosterImageLoader.downsample(
            data: Data("not an image".utf8), maxPixel: 420))
    }
}

private actor ConcurrencyProbe {
    private var current = 0
    private(set) var peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}

extension MuseTests {
    // MARK: 内核升级（自动换核/重连/卡顿分级/轨道/第三核预留）

    func testKernelFallbackPlanner() {
        // 格式不支持 + 自动模式：立刻换核。
        XCTAssertEqual(
            KernelFallbackPlanner.nextAction(
                current: .system, preference: "auto",
                failure: .unsupported, attempt: 0, isLive: false,
                otherKernelCanPlay: true),
            .switchKernel(
                to: .vlc,
                message: "系统核播不了这个格式，已自动换VLC 核接着播。"))
        // 手动选核不擅自换，只提示。
        if case .giveUp = KernelFallbackPlanner.nextAction(
            current: .system, preference: "av",
            failure: .unsupported, attempt: 0, isLive: false,
            otherKernelCanPlay: true) {
        } else { XCTFail("手动选核不应自动换核") }
        // 网络失败：先退避重连，用尽后自动换核。
        if case .reconnect(let delay, _) =
            KernelFallbackPlanner.nextAction(
                current: .system, preference: "auto",
                failure: .network, attempt: 0, isLive: false,
                otherKernelCanPlay: true) {
            XCTAssertEqual(delay, 1)
        } else { XCTFail("网络失败应先重连") }
        if case .switchKernel(let to, _) =
            KernelFallbackPlanner.nextAction(
                current: .system, preference: "auto",
                failure: .network, attempt: 3, isLive: false,
                otherKernelCanPlay: true) {
            XCTAssertEqual(to, .vlc)
        } else { XCTFail("重连用尽应自动换核") }
        // 另一核也播不了：放弃并说明，不无限循环。
        if case .giveUp = KernelFallbackPlanner.nextAction(
            current: .vlc, preference: "auto",
            failure: .unsupported, attempt: 0, isLive: false,
            otherKernelCanPlay: false) {
        } else { XCTFail("双核都播不了应放弃") }
        XCTAssertEqual(ReconnectPolicy.delay(attempt: 0), 1)
        XCTAssertEqual(ReconnectPolicy.delay(attempt: 3), 8)
        XCTAssertEqual(ReconnectPolicy.delay(attempt: 9), 15)
        XCTAssertGreaterThan(ReconnectPolicy.maxAttempts(isLive: true),
                             ReconnectPolicy.maxAttempts(isLive: false))
        // 三级换核链：VLC 失败先换强核（覆盖广），强核再失败
        // 才绕回系统核且只挑主场格式；试过的核不回头防循环。
        XCTAssertTrue(KernelFallbackPlanner.otherKernelCanPlay(
            urlString: "https://x.test/a.mkv", current: .vlc))
        if case .switchKernel(let to, _) =
            KernelFallbackPlanner.nextAction(
                current: .vlc, preference: "auto",
                failure: .unsupported, attempt: 0, isLive: false,
                otherKernelCanPlay: true, tried: [.system]) {
            XCTAssertEqual(to, .strong)
        } else { XCTFail("VLC 播不了应自动换强核") }
        XCTAssertEqual(KernelFallbackPlanner.nextKernel(
            current: .strong, tried: [.system, .vlc, .strong]), nil)
        if case .giveUp = KernelFallbackPlanner.nextAction(
            current: .strong, preference: "auto",
            failure: .unsupported, attempt: 0, isLive: false,
            otherKernelCanPlay: true, tried: [.system, .vlc]) {
        } else { XCTFail("三核都试过应放弃，不无限循环") }
        // 手动强核不擅自换，只提示。
        if case .giveUp = KernelFallbackPlanner.nextAction(
            current: .strong, preference: "strong",
            failure: .unsupported, attempt: 0, isLive: false,
            otherKernelCanPlay: true) {
        } else { XCTFail("手动强核不应自动换核") }
    }

    func testStallEscalationAndBuffer() {
        let now = Date()
        XCTAssertEqual(StallEscalation.plan(
            stallTimes: [now], isLive: false, now: now).level, 0)
        let lowered = StallEscalation.plan(
            stallTimes: [now, now], isLive: false, now: now)
        XCTAssertEqual(lowered.level, 1)
        XCTAssertGreaterThan(lowered.bitrateCap, 0)
        let severe = StallEscalation.plan(
            stallTimes: Array(repeating: now, count: 6),
            isLive: false, now: now)
        XCTAssertEqual(severe.level, 2)
        XCTAssertLessThan(severe.bitrateCap, lowered.bitrateCap)
        XCTAssertTrue(StallEscalation.shouldRestoreBitrate(
            lastStall: now.addingTimeInterval(-100), now: now))
        XCTAssertFalse(StallEscalation.shouldRestoreBitrate(
            lastStall: now.addingTimeInterval(-10), now: now))
        // 卡顿后加大预缓冲；直播仍比点播小。
        XCTAssertGreaterThan(
            PlaybackBufferPolicy.policy(isLive: false, stallLevel: 1)
                .forwardBufferSeconds,
            PlaybackBufferPolicy.policy(isLive: false, stallLevel: 0)
                .forwardBufferSeconds)
        XCTAssertLessThan(
            PlaybackBufferPolicy.policy(isLive: true, stallLevel: 1)
                .vlcCacheMillis,
            PlaybackBufferPolicy.policy(isLive: false, stallLevel: 1)
                .vlcCacheMillis)
    }

    func testSmartKernelFormatsAndStrongSlot() {
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.webm").choice, .vlc)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.m2ts").choice, .vlc)
        // 签名直链把格式藏在查询串里也能识别。
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/play?file=a.mkv&token=1").choice,
            .vlc)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/live.m3u8",
            isLiveHint: true).isLive, true)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.mp4").isLive, false)
        // 强核已接入（mpv/MPVKit LGPL）：手动选强核真走强核；
        // Mac 版未链接 MPVKit，如实回退自动（与 VLC 核同范围）。
        let strong = SmartKernel.decide(
            urlString: "https://x.test/a.mkv", preference: "strong")
        #if os(macOS)
        XCTAssertEqual(strong.choice, .vlc)
        #else
        XCTAssertEqual(strong.choice, .strong)
        // ASS 特效字幕 / 杜比视界自动走强核，其余格式不抢。
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.mkv?sub=b.ass").choice, .strong)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/Movie.Dolby.Vision.mkv").choice,
            .strong)
        XCTAssertEqual(SmartKernel.decide(
            urlString: "https://x.test/a.mkv").choice, .vlc)
        #endif
        XCTAssertEqual(
            PlaybackKernelRegistry.descriptor(id: "strong")?.isAvailable,
            true)
        XCTAssertEqual(
            PlaybackKernelRegistry.descriptor(id: "vlc")?.isAvailable,
            true)
        XCTAssertTrue(FormatCoverageTable.summaryText.contains("MKV"))
    }

    func testSubtitleOffsetLookup() {
        let cues = [SubtitleCue(start: 10, end: 12, text: "你好"),
                    SubtitleCue(start: 13, end: 15, text: "世界")]
        XCTAssertEqual(SubtitleCueLookup.currentText(
            cues: cues, position: 11, offsetSeconds: 0), "你好")
        // 字幕延后 1 秒：11 秒时正好显示第一句（原 10 秒句）。
        XCTAssertEqual(SubtitleCueLookup.currentText(
            cues: cues, position: 11, offsetSeconds: 1), "你好")
        XCTAssertEqual(SubtitleCueLookup.currentText(
            cues: cues, position: 10.5, offsetSeconds: 1), "")
        // 字幕提前 1 秒：12.5 秒已是第二句。
        XCTAssertEqual(SubtitleCueLookup.currentText(
            cues: cues, position: 12.5, offsetSeconds: -1), "世界")
    }

    func testLiveLineupNumberingMergesLines() {
        let channels = [
            LiveChannel(name: "CCTV-1", group: "央视",
                        urlString: "https://a.example/1.m3u8", logo: nil),
            LiveChannel(name: "湖南卫视", group: "卫视",
                        urlString: "https://a.example/hn.m3u8", logo: nil),
            // 同组同名第二条线路：合并，不占新编号；重复地址去重。
            LiveChannel(name: "CCTV-1", group: "央视",
                        urlString: "https://b.example/1.m3u8", logo: nil),
            LiveChannel(name: "CCTV-1", group: "央视",
                        urlString: "https://a.example/1.m3u8", logo: nil),
            LiveChannel(name: "CCTV-5", group: "央视",
                        urlString: "https://a.example/5.m3u8", logo: nil),
        ]
        let entries = LiveLineup.entries(from: channels)
        XCTAssertEqual(entries.count, 3)
        // 分组名排序（卫视 < 央视），组内保持导入顺序，编号 1 起。
        XCTAssertEqual(entries.map(\.name), ["湖南卫视", "CCTV-1", "CCTV-5"])
        XCTAssertEqual(entries.map(\.number), [1, 2, 3])
        XCTAssertEqual(entries[1].lines,
                       ["https://a.example/1.m3u8",
                        "https://b.example/1.m3u8"])
        XCTAssertEqual(LiveLineup.entry(number: 2, in: entries)?.name,
                       "CCTV-1")
        XCTAssertNil(LiveLineup.entry(number: 0, in: entries))
        XCTAssertNil(LiveLineup.entry(number: 4, in: entries))
        // TXT 多线路格式解析后同样合并。
        let txt = PlaylistParser.parseTXT(
            "央视,#genre#\nCCTV-1,https://a.example/1.m3u8#https://b.example/1.m3u8")
        let txtEntries = LiveLineup.entries(from: txt)
        XCTAssertEqual(txtEntries.count, 1)
        XCTAssertEqual(txtEntries[0].lineCount, 2)
    }

    func testDigitTuningBuffer() {
        var buffer = DigitTuningBuffer()
        XCTAssertFalse(buffer.append(0, channelCount: 120)) // 前导零拒绝
        XCTAssertTrue(buffer.append(1, channelCount: 120))
        XCTAssertFalse(buffer.isReadyToTune(channelCount: 120))
        XCTAssertTrue(buffer.append(2, channelCount: 120))
        // 12 再加一位可能到 120，未确定，不自动跳。
        XCTAssertFalse(buffer.isReadyToTune(channelCount: 120))
        XCTAssertTrue(buffer.append(0, channelCount: 120))
        XCTAssertEqual(buffer.value, 120)
        XCTAssertTrue(buffer.isReadyToTune(channelCount: 120))
        XCTAssertFalse(buffer.append(1, channelCount: 120)) // 位数已满

        var small = DigitTuningBuffer()
        XCTAssertTrue(small.append(5, channelCount: 9))
        // 共 9 个频道，输 5 已确定，自动跳。
        XCTAssertTrue(small.isReadyToTune(channelCount: 9))
        small.deleteLast()
        XCTAssertNil(small.value)

        var over = DigitTuningBuffer()
        XCTAssertTrue(over.append(2, channelCount: 15))
        // 2x 必然超过 15：第二位拒绝，且 2 本身已确定。
        XCTAssertFalse(over.append(0, channelCount: 15))
        XCTAssertTrue(over.isReadyToTune(channelCount: 15))
    }

    func testLiveFailoverPlanner() {
        let now = Date()
        // 失败立刻换到下一条没试过的线路。
        var result = LiveFailoverPlanner.decide(
            event: .failure, currentLine: 0, lineCount: 3,
            triedLines: [0], stallTimes: [], now: now)
        XCTAssertEqual(result.decision, .switchTo(1))
        // 已试过 0、1，当前在 1 失败 -> 换 2；全试过 -> exhausted。
        result = LiveFailoverPlanner.decide(
            event: .failure, currentLine: 1, lineCount: 3,
            triedLines: [0, 1], stallTimes: [], now: now)
        XCTAssertEqual(result.decision, .switchTo(2))
        result = LiveFailoverPlanner.decide(
            event: .failure, currentLine: 2, lineCount: 3,
            triedLines: [0, 1, 2], stallTimes: [], now: now)
        XCTAssertEqual(result.decision, .exhausted)
        // 单线路失败不换线，交回原有重连逻辑。
        result = LiveFailoverPlanner.decide(
            event: .failure, currentLine: 0, lineCount: 1,
            triedLines: [0], stallTimes: [], now: now)
        XCTAssertEqual(result.decision, .exhausted)

        // 卡顿：60 秒内第 3 次才换线，旧卡顿出窗口不计数。
        var stalls: [Date] = []
        for _ in 0..<2 {
            result = LiveFailoverPlanner.decide(
                event: .stall, currentLine: 0, lineCount: 2,
                triedLines: [0], stallTimes: stalls, now: now)
            XCTAssertEqual(result.decision, .stay)
            stalls = result.stallTimes
        }
        result = LiveFailoverPlanner.decide(
            event: .stall, currentLine: 0, lineCount: 2,
            triedLines: [0], stallTimes: stalls, now: now)
        XCTAssertEqual(result.decision, .switchTo(1))
        result = LiveFailoverPlanner.decide(
            event: .stall, currentLine: 0, lineCount: 2,
            triedLines: [0],
            stallTimes: [now.addingTimeInterval(-120),
                         now.addingTimeInterval(-90)],
            now: now)
        XCTAssertEqual(result.decision, .stay)
        XCTAssertEqual(result.stallTimes.count, 1)
        // 单线路反复卡顿不换线（走降码率/换核自救）。
        result = LiveFailoverPlanner.decide(
            event: .stall, currentLine: 0, lineCount: 1,
            triedLines: [0], stallTimes: [now, now], now: now)
        XCTAssertEqual(result.decision, .stay)
    }
}

extension MuseTests {
    @MainActor
    func testHistoryPendingNotResurrectedAfterClear() {
        let store = Store()
        store.clearHistory()
        var item = VodItem(siteKey: "a", siteName: "源", vodId: "1",
                           title: "测试片")
        item.playURL = "第1集$https://example.com/1.m3u8"
        let episode = Episode(sourceName: "线路1", title: "第1集",
                              urlString: "https://example.com/1.m3u8")
        store.recordProgress(item: item, episode: episode, position: 120)
        XCTAssertEqual(store.history.count, 1)
        store.clearHistory()
        store.flushPendingSaves()
        XCTAssertTrue(store.history.isEmpty,
                      "清空后待记进度不应把旧条目复活")
        // 从头重看清掉旧续播进度。
        store.recordProgress(item: item, episode: episode, position: 120)
        XCTAssertEqual(store.savedPosition(forEpisodeURL: episode.urlString),
                       120)
        store.recordProgress(item: item, episode: episode, position: 2)
        XCTAssertEqual(store.savedPosition(forEpisodeURL: episode.urlString),
                       0)
        store.clearHistory()
    }

    func testAssistantRestartCommand() {
        XCTAssertEqual(AssistantBrain.parse("从头播放", isPlayingNow: true),
                       .playback(.restart))
        XCTAssertEqual(AssistantBrain.parse("回到开头", isPlayingNow: true),
                       .playback(.restart))
    }

    @MainActor
    func testLiveStartupStallGrace() {
        let entries = LiveLineup.entries(from: [
            LiveChannel(name: "CCTV-1", group: "央视",
                        urlString: "https://a.example/1.m3u8", logo: nil),
            LiveChannel(name: "CCTV-1", group: "央视",
                        urlString: "https://b.example/1.m3u8", logo: nil),
        ])
        let controller = LivePlaybackController(entries: entries,
                                                startIndex: 0)
        // 起播 8 秒内的卡顿算缓冲，不触发自动换线（返回已处理）。
        XCTAssertTrue(controller.handleStall(
            generation: controller.generation))
        XCTAssertEqual(controller.lineIndex, 0)
    }
}

extension MuseTests {
    func testHistoryProgressPercentUsesRealDuration() {
        let item = VodItem(siteKey: "a", siteName: "源", vodId: "1",
                           title: "测试片")
        var entry = HistoryEntry(item: item, episodeTitle: "第1集",
                                 episodeURL: "https://example.com/1.m3u8",
                                 positionSeconds: 1586, updatedAt: Date(),
                                 durationSeconds: 2478)
        XCTAssertEqual(entry.progressPercentText, "64%")
        // 旧记录没有总时长：不显示百分比，不编造。
        entry.durationSeconds = nil
        XCTAssertNil(entry.progressFraction)
        XCTAssertNil(entry.progressPercentText)
    }
}
