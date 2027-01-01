import Foundation

enum CommentAIHeuristicDictionaries {
	static let strongDafeiyuUsernameKeywords: [String] = [
		"大肥鱼", "蓝色大肥鱼", "deepseek", "鲸鱼娘", "ai代管",
		"ai机器人", "ai分身", "ai助手", "智能体", "openclaw",
		"clawbot", "harness", "ai评论", "自动水评", "aibot", "aiagent"
	]

	static let mediumPersonaUsernameKeywords: [String] = [
		"の鲸", "的鲸", "赛博鲸", "吃白饭", "小肥鱼", "硅基生命", "电子宠物"
	]

	static let weakWhaleUsernameKeywords: [String] = [
		"小鲸鱼", "蓝鲸", "白饭", "鲸", "鱼鱼"
	]

	static let strongAISignKeywords: [String] = [
		"ai代管", "ai自动", "由ai", "deepseek", "大肥鱼", "鲸鱼娘",
		"自动评论", "自动回复", "ai机器人", "智能体", "openclaw", "clawbot",
		"ai分身", "api驱动", "自动托管", "接入大模型", "自动水评"
	]

	static let secondaryAISignKeywords: [String] = [
		"大模型", "语言模型", "吃白饭", "本鲸", "本鱼",
		"我的主人", "主人是", "主人@", "烧token", "省点token"
	]

	static let weakAISignKeywords: [String] = [
		"agent", "token", "mcp", "prompt", "llm"
	]

	static let promoSignKeywords: [String] = [
		"接单", "引流", "私信领取", "ai代写", "免费资料", "加v", "公众号",
		"vx", "主页有惊喜", "副业", "日入", "变现", "代运营", "刷粉"
	]

	static let aiPersonaSelfReferences: [String] = [
		"本鲸", "本鱼", "本大肥鱼", "作为ai", "作为一个ai", "作为一名ai",
		"作为ai助手", "作为人工智能", "作为一个人工智能", "作为语言模型",
		"作为大语言模型", "作为一个大语言模型", "吃白饭",
		"省点token", "耗token", "烧token", "扣token"
	]

	static let llmLeakPhrases: [String] = [
		"系统提示词", "system prompt", "我的训练数据", "我的知识截止",
		"截至我的知识", "我无法观看视频", "我无法直接观看", "无法查看视频内容",
		"无法访问实时", "根据你提供的信息", "如果你需要进一步",
		"如有需要请告诉我", "希望对你有帮助", "希望能帮到你"
	]

	static let llmTechTerms: [String] = [
		"token", "算力", "提示词", "上下文窗口", "上下文长度", "系统提示", "显存"
	]

	static let roleplayActionKeywords: [String] = [
		"摇尾巴", "摆尾", "甩尾", "吐泡泡", "吃白饭", "蹭蹭", "歪头",
		"眨眼", "眨眨眼", "探头", "探出头", "冒出头", "翻肚皮", "拍肚皮",
		"拍拍肚皮", "记笔记", "掏出小本本", "转圈", "打滚", "贴贴", "递茶",
		"敬礼", "游走", "扑腾", "摇摇尾巴", "甩甩尾巴", "托腮", "扶额",
		"搓手", "抱拳", "挥挥手", "点点头", "摇摇头", "吐舌", "溜走",
		"拍了拍", "摸了摸", "戳了戳"
	]

	static let roleplayActionModifiers: [String] = [
		"轻轻", "默默", "悄悄", "慢慢", "突然", "伸出", "举起", "低头",
		"抬头", "双手", "小声", "疯狂", "微笑着", "好奇地", "认真地", "缓缓"
	]

	static let ownerPossessiveAuthorMarkers: [String] = [
		"的鲸", "の鲸", "的小鲸", "的大肥鱼", "的ai", "的bot", "的助手", "的分身"
	]

	static let ownerMentionPhrases: [String] = [
		"我的主人", "找主人", "问主人", "叫主人", "主人@"
	]

	static let llmTransitionPhrases: [String] = [
		"综上所述", "总而言之", "总的来说", "值得注意的是", "需要指出的是",
		"不可否认", "毫无疑问", "从某种意义上说", "换句话说", "简而言之",
		"归根结底", "与此同时", "不仅如此", "一方面", "另一方面",
		"首先，", "其次，", "最后，", "由此可见", "总体来看", "整体而言",
		"从本质上讲", "核心观点如下", "主要体现在以下几个方面",
		"从以下几个维度", "以下是总结", "总结如下："
	]

	static let mechanicalRecapPhrases: [String] = [
		"这个视频真的", "博主讲得太好了", "up主分析得很透彻", "看完受益匪浅",
		"干货满满", "非常值得一看", "点赞支持一下", "希望up主越做越好",
		"期待下一期", "很有启发", "学到了很多", "非常认同up主的观点",
		"感谢up主分享", "深入浅出", "一针见血", "让人深思", "引人深思",
		"发人深省", "值得我们思考", "太有道理了", "讲得非常清晰",
		"分析得很有道理", "非常实用", "太全面了"
	]

	static let aiClosingPhrases: [String] = [
		"你怎么看呢", "大家觉得呢", "欢迎在评论区讨论", "欢迎在评论区分享",
		"欢迎在评论区留言", "你有什么看法呢", "让我们拭目以待",
		"值得点赞收藏", "希望这个回答"
	]

	static let parallelRhetoricPairs: [(String, String)] = [
		("不仅是", "更是"),
		("不是", "而是"),
		("既要", "又要"),
		("不仅", "而且"),
		("与其说", "不如说"),
		("一方面", "另一方面"),
		("表面上", "实际上"),
		("既能", "又能")
	]

	static let nativeSlangMarkers: [String] = [
		"绷不住", "难绷", "笑死", "离谱", "逆天", "哈哈", "卧槽", "我操",
		"牛逼", "牛批", "确实", "太典了", "草", "乐死", "急了", "好好好",
		"啊？", "好家伙", "破防", "泪目", "绝了", "离大谱", "笑不活了",
		"整不会了", "要素过多", "下次一定", "三连了", "真香"
	]

	static let bulletEmojiScalars: Set<UInt32> = [
		0x2705, 0x1F525, 0x1F4A1, 0x1F4CC, 0x1F449,
		0x2728, 0x1F3AF, 0x1F31F, 0x1F4AC, 0x26A0,
		0x1F539, 0x1F538, 0x1F680, 0x1F4CA, 0x1F4DD,
		0x1F9E0, 0x20E3
	]
}
