import Foundation

/// Pages whose text is nobody's business but the user's: logins, banks, mail, payments, accounts,
/// chats and documents. They are never handed to the browser's translation. This is told by the
/// address and the title, so it is generous: a page it is wrong about is translated on this Mac.
enum PrivatePages {
    static func contains(_ url: URL) -> Bool {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false), let host = parts.host?.lowercased(), !host.isEmpty else { return true }
        // A device or a server at home or at work, or a name and password in the address.
        if !host.contains(".") || host.contains(":") || host.allSatisfy({ $0.isNumber || $0 == "." }) || parts.user != nil { return true }
        if let port = parts.port, port != 80, port != 443 { return true }
        if [".local", ".localhost", ".internal", ".intranet", ".lan", ".home", ".corp", ".test", ".home.arpa"].contains(where: host.hasSuffix) { return true }
        if sites.contains(where: { host == $0 || host.hasSuffix("." + $0) }), !open.contains(host) { return true }

        // The last part is a country or the like: ".id" and ".my" are not somebody's own page.
        let labels = host.split(separator: ".").dropLast().map(String.init)
        if labels.contains(where: { hosts.contains($0) || $0.contains("bank") }) || isPrivate(labels, also: hosts) { return true }
        // Pages of one window are often told apart only after the #.
        if isPrivate([parts.path, parts.fragment ?? ""], also: []) { return true }
        for item in parts.queryItems ?? [] {
            let name = item.name.lowercased()
            if keys.contains(name) || name.contains("token") || name.contains("session") || isPrivate([item.value ?? ""], also: []) { return true }
        }
        return false
    }

    /// Titles are only searched for what a login page is called. News have titles as well.
    static func isPrivate(title: String) -> Bool {
        let title = title.lowercased().precomposedStringWithCompatibilityMapping
        if titles.contains(where: title.contains) { return true }
        let words = split(title)
        return zip(words, words.dropFirst()).contains { pairs.contains($0 + $1) } || words.contains { ["login", "logon", "signin", "signup", "password", "passwort", "webmail", "checkout"].contains($0) }
    }

    /// A place to write a mail or a document in, not a search field or a short comment.
    static func isEditor(_ size: CGSize, isTextArea: Bool) -> Bool {
        size.height >= (isTextArea ? 110 : 160) && size.width >= 280
    }

    // MARK: Words

    private static func isPrivate(_ texts: [String], also more: Set<String>) -> Bool {
        texts.contains { text in
            let text = (text.removingPercentEncoding ?? text).lowercased().precomposedStringWithCompatibilityMapping
            if native.contains(where: text.contains) { return true }
            let all = split(text)
            if all.contains(where: { words.contains($0) || more.contains($0) || isLikeLogin($0) }) { return true }
            // "sign-in", "sign_in", "my/page", "iniciar-sesion"
            return zip(all, all.dropFirst()).contains { pairs.contains($0 + $1) }
        }
    }

    /// Accents are dropped, so "sesión" is found as "sesion".
    private static func split(_ text: String) -> [String] {
        text.folding(options: .diacriticInsensitive, locale: nil).split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// "userlogin", "loginform". Not the "login" in "blogindex", nor the "signin" in "designing".
    private static func isLikeLogin(_ word: String) -> Bool {
        var word = word
        for other in ["design", "catalog", "blog"] { word = word.replacingOccurrences(of: other, with: " ") }
        return parts.contains(where: word.contains)
    }

    private static let parts = ["login", "logon", "signin", "signon", "signup", "password", "passwort", "passwd", "webmail", "checkout", "banking", "payment",
                                "mypage", "myaccount", "sparkasse", "volksbank", "raiffeisen", "creditcard", "kreditkarte", "paypal"]

    private static let pairs: Set = ["signin", "signon", "signup", "login", "logon", "mypage", "myaccount", "myprofile", "myorders", "mypages", "webmail", "checkout", "creditcard",
                                     "ebanking", "netbank", "ebank", "onlinebanking", "etax", "iniciarsesion", "iniciosesion", "seconnecter", "moncompte", "meinkonto", "micuenta", "minhaconta",
                                     "loggain", "loggin", "logginn", "logind", "zalogujsie", "dangnhap", "girisyap", "ilmiomio", "mioaccount"]

    private static let words: Set = [
        // Logins and accounts
        "auth", "oauth", "oauth2", "sso", "saml", "idp", "openid", "otp", "2fa", "mfa", "verify", "verification", "register", "registration", "recover", "reset",
        "account", "accounts", "profile", "settings", "preferences", "admin", "dashboard", "console", "member", "members", "membership", "me",
        "anmelden", "anmeldung", "einloggen", "registrieren", "konto", "einstellungen", "connexion", "identification", "inscription", "compte", "comptes", "acceso", "cuenta", "cuentas", "registro",
        "entrar", "conta", "cadastro", "accedi", "accesso", "inloggen", "zaloguj", "logowanie", "giris", "hesap", "kaiin", "touroku", "masuk", "vhod", "voyti",
        // Mail, chats and notices
        "mail", "email", "mails", "inbox", "postfach", "compose", "draft", "drafts", "message", "messages", "messaging", "messenger", "dm", "chat", "chats", "direct", "conversation", "conversations", "notifications",
        // Buying and money
        "cart", "carts", "basket", "bag", "order", "orders", "purchase", "purchases", "pay", "payments", "billing", "invoice", "invoices", "receipt", "receipts", "wallet", "subscription", "subscriptions", "transfer",
        "bank", "banco", "banca", "banque", "warenkorb", "bestellung", "bestellungen", "kasse", "rechnung", "rechnungen", "panier", "commande", "commandes", "facture", "factures", "paiement", "carrito", "pedido", "pedidos", "factura", "pago",
        "carrinho", "pagamento", "carrello", "ordine", "ordini", "winkelwagen", "koszyk", "sepet", "kago", "chumon",
        // Health, taxes and insurance
        "patient", "patients", "health", "medical", "insurance", "hoken", "tax", "taxes", "zeikin", "myna", "mynaportal",
        // Services people talk and work in
        "slack", "teams", "discord", "whatsapp", "telegram", "wechat", "outlook", "gmail",
    ]

    /// Only as a part of the host's name.
    private static let hosts: Set = [
        "my", "id", "app", "secure", "ssl", "portal", "intranet", "vpn", "remote", "owa", "exchange", "calendar", "drive", "docs", "cloud", "files", "crm", "erp", "hr",
        "smbc", "mufg", "mizuho", "resona", "saisoncard", "jcb", "aeon", "sbisec", "securities", "shoken", "nomura", "daiwa", "monex", "card", "bitflyer", "coincheck",
        "chase", "hsbc", "citi", "wellsfargo", "barclays", "barclaycard", "lloyds", "natwest", "santander", "bbva", "ing", "bnpparibas", "creditagricole", "labanquepostale", "boursorama", "societegenerale",
        "ubs", "postfinance", "n26", "revolut", "wise", "monzo", "klarna", "unicredit", "intesasanpaolo", "itau", "bradesco", "nubank", "sberbank", "tinkoff", "icbc", "ccb", "boc", "cmbchina", "alipay", "tosspayments", "toss", "kakaopay", "paypay",
        "dkb", "comdirect", "caixabank", "amex", "americanexpress", "visa", "mastercard", "stripe", "coinbase", "binance", "kraken", "fidelity", "schwab", "paypal", "venmo",
        "elster", "impots", "irs", "nta", "ameli", "doctolib", "nhs",
    ]

    private static let sites = [
        "google.com", "notion.so", "notion.com", "notion.site", "wx.qq.com", "mail.qq.com", "docs.qq.com", "feishu.cn", "larksuite.com", "dingtalk.com",
        "live.com", "office.com", "office365.com", "microsoft365.com", "microsoftonline.com", "sharepoint.com", "onedrive.com", "icloud.com", "dropbox.com", "box.com", "evernote.com",
        "atlassian.net", "trello.com", "asana.com", "monday.com", "clickup.com", "linear.app", "airtable.com", "coda.io", "quip.com", "figma.com", "miro.com", "overleaf.com", "salesforce.com", "force.com", "zoho.com",
        "facebook.com", "messenger.com", "linkedin.com", "line.me", "chatwork.com", "proton.me", "tutanota.com", "fastmail.com", "gmx.net", "gmx.de", "web.de", "zoom.us", "webex.com",
        "chatgpt.com", "claude.ai", "myna.go.jp", "e-tax.nta.go.jp",
    ]
    /// Pages for everyone on the sites above.
    private static let open: Set = ["www.google.com", "news.google.com", "support.google.com", "developers.google.com", "blog.google.com"]

    private static let keys: Set = ["sid", "sig", "signature", "code", "otp", "auth", "key", "secret", "invite", "ticket", "jwt", "password", "pwd", "email"]

    private static let native = [
        "ログイン", "ログオン", "サインイン", "サインアップ", "会員", "マイページ", "パスワード", "カート", "買い物かご", "注文", "購入", "支払", "決済", "口座", "銀行", "メール", "受信", "アカウント", "確定申告", "マイナポータル",
        "登录", "登錄", "登入", "登陆", "注册", "註冊", "账户", "賬戶", "帐户", "帳戶", "账号", "帳號", "密码", "密碼", "购物车", "購物車", "订单", "訂單", "支付", "付款", "银行", "銀行", "邮箱", "郵箱", "信箱",
        "로그인", "회원", "마이페이지", "비밀번호", "장바구니", "주문", "결제", "은행", "계좌", "메일",
        "войти", "вход", "логин", "пароль", "кабинет", "корзина", "заказ", "оплата", "банк", "почта", "увійти", "кошик",
        "دخول", "كلمة المرور", "حساب", "ورود", "เข้าสู่ระบบ", "ธนาคาร", "लॉगिन", "बैंक",
    ].map { $0.precomposedStringWithCompatibilityMapping }

    private static let titles = [
        "ログイン", "サインイン", "マイページ", "パスワード", "会員登録", "登录", "登入", "登錄", "密码", "密碼", "로그인", "비밀번호", "войти", "пароль", "увійти", "anmelden", "einloggen", "se connecter", "connexion",
        "iniciar sesión", "iniciar sessão", "fazer login", "accedi", "inloggen", "zaloguj", "giriş yap", "đăng nhập", "تسجيل الدخول", "เข้าสู่ระบบ", "लॉगिन",
    ].map { $0.precomposedStringWithCompatibilityMapping }
}
