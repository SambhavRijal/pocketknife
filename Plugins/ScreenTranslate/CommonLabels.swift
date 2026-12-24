import Foundation

/// Words that are on almost every page and button. The fast model has no context for a single
/// word and turns "Cancel" into "Cancellation"; these are right, and there at once.
enum CommonLabels {
    static func answer(_ text: String, from source: String, to target: String) -> String? {
        guard ScreenReader.same(source, "ja"), ScreenReader.same(target, "en") else { return nil }
        return japanese[text]
    }

    /// Characters that text recognition mixes up, in words where only one of them makes sense.
    static func corrected(_ text: String) -> String {
        guard text.contains(where: { "溝贈講晴瞒ーロ".contains($0) }) else { return text }
        return mistakes.reduce(text) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    private static let mistakes = [("溝入", "購入"), ("贈入", "購入"), ("講入", "購入"), ("晴入", "購入"), ("瞒入", "購入"), ("溝読", "購読"), ("ー覧", "一覧"), ("ー般", "一般"), ("ー部", "一部"), ("ログアウ卜", "ログアウト")]

    private static let japanese = [
        "購入する": "Buy", "購入": "Buy", "購入履歴": "Purchase history", "今すぐ購入": "Buy now", "カートに入れる": "Add to cart", "カート": "Cart", "買い物かご": "Cart",
        "注文": "Order", "注文履歴": "Order history", "送料無料": "Free shipping", "在庫あり": "In stock", "在庫なし": "Out of stock", "売り切れ": "Sold out", "新着": "New", "期間限定": "Limited time",
        "キャンセル": "Cancel", "保存": "Save", "保存する": "Save", "削除": "Delete", "削除する": "Delete", "編集": "Edit", "追加": "Add", "更新": "Update", "更新する": "Refresh", "変更": "Change",
        "送信": "Send", "送信する": "Send", "確認": "Confirm", "閉じる": "Close", "開く": "Open", "戻る": "Back", "次へ": "Next", "前へ": "Previous", "完了": "Done", "続ける": "Continue", "共有": "Share",
        "コピー": "Copy", "ダウンロード": "Download", "アップロード": "Upload", "検索": "Search", "検索する": "Search", "絞り込み": "Filter", "並べ替え": "Sort", "表示": "View", "非表示": "Hide",
        "設定": "Settings", "通知": "Notifications", "メニュー": "Menu", "ホーム": "Home", "トップ": "Top", "マイページ": "My page", "プロフィール": "Profile", "アカウント": "Account",
        "ログイン": "Log in", "ログアウト": "Log out", "会員登録": "Sign up", "新規登録": "Sign up", "新規会員登録": "Sign up", "無料登録": "Sign up free", "パスワード": "Password", "メールアドレス": "Email address",
        "お問い合わせ": "Contact us", "ヘルプ": "Help", "よくある質問": "FAQ", "利用規約": "Terms of use", "プライバシーポリシー": "Privacy policy", "プライバシー": "Privacy", "会社概要": "Company", "特定商取引法": "Legal notice",
        "一覧": "List", "もっと見る": "See more", "すべて見る": "See all", "すべて": "All", "詳細": "Details", "詳しく見る": "Learn more", "詳しくはこちら": "Learn more", "おすすめ": "Recommended", "人気": "Popular",
        "ランキング": "Ranking", "お気に入り": "Favorites", "いいね": "Like", "コメント": "Comments", "フォロー": "Follow", "フォロー中": "Following", "フォロワー": "Followers", "メッセージ": "Messages",
        "ニュース": "News", "速報": "Breaking", "主要": "Top", "国内": "Japan", "国際": "World", "経済": "Business", "エンタメ": "Entertainment", "スポーツ": "Sports", "科学": "Science", "ライフ": "Life", "地域": "Local",
        "ライブ": "Live", "動画": "Videos", "画像": "Images", "地図": "Maps", "カテゴリ": "Category", "カテゴリー": "Category", "タグ": "Tags", "記事": "Articles", "本": "Books", "映画": "Movies", "ゲーム": "Games", "アニメ": "Anime",
        "エキスパート": "Experts", "オリジナル": "Original", "質問": "Questions", "広告": "Ad", "目次": "Contents", "概要": "Overview", "歴史": "History", "脚注": "Footnotes", "関連項目": "See also", "外部リンク": "External links",
        "標準": "Standard", "小": "Small", "大": "Large", "自動": "Automatic", "ライト": "Light", "ダーク": "Dark", "テキスト": "Text", "幅": "Width", "色": "Color", "オン": "On", "オフ": "Off", "はい": "Yes", "いいえ": "No",
        "今日": "Today", "昨日": "Yesterday", "明日": "Tomorrow", "急上昇": "Trending", "ストア": "Store", "サポート": "Support", "アクセサリ": "Accessories", "アクセサリー": "Accessories", "公式": "Official", "無料": "Free",
    ]
}
