import Foundation

/// "3億120万" is counted in steps of ten thousand. When one of its parts has fewer than four digits
/// the translation model leaves the missing noughts out, and makes 31.2 million of it instead of
/// 301.2. Those numbers are worked out here, before the text is translated. The others it gets right.
enum LargeNumbers {
    private static let units: [Character: Decimal] = ["万": 10_000, "萬": 10_000, "億": 100_000_000, "亿": 100_000_000, "兆": 1_000_000_000_000,
                                                      "만": 10_000, "억": 100_000_000, "조": 1_000_000_000_000]

    static func written(out text: String, from source: String, to target: String) -> String {
        guard ScreenReader.isCJKLanguage(source), !ScreenReader.isCJKLanguage(target) else { return text }
        // Nobody counts dollars or people in thousandths: the point of "59.207ドル" was a comma.
        let text = !text.contains(".") ? text : text.replacingOccurrences(of: #"(?<![0-9.,])([1-9][0-9]{0,2})\.([0-9]{3})(?=(\s?\[[0-9]+\])?\s?(ドル|円|人|件|回|名|台))"#, with: "$1,$2", options: .regularExpression)
        guard text.contains(where: { units[$0] != nil }) else { return text }
        let all = Array(text)
        var result = "", i = 0
        while i < all.count {
            guard digit(all[i]) != nil else { result.append(all[i]); i += 1; continue }
            if let (value, end) = number(all, i) { result += value; i = end; continue }
            // Nothing to put right, or not understood: then none of it is touched.
            while i < all.count, digit(all[i]) != nil || units[all[i]] != nil || ",.，．".contains(all[i]) { result.append(all[i]); i += 1 }
        }
        return result
    }

    private static func digit(_ c: Character) -> Int? { c.isASCII || ("０"..."９").contains(c) ? c.wholeNumberValue : nil }

    /// The number that starts at `start`, when it has several parts and has to be put right.
    private static func number(_ all: [Character], _ start: Int) -> (String, Int)? {
        var i = start, total = Decimal(0), last: Decimal?, parts = 0, plain = "", isShort = false
        while i < all.count {
            var digits = "", at = i, count = 0
            // Recognition can see a space between two parts, but then the next one has all of its digits.
            while parts > 0, at < all.count, all[at] == " " { at += 1 }
            let hasSpace = at > i
            while at < all.count {
                if let d = digit(all[at]) { digits.append(String(d)); count += 1 } else if !",，".contains(all[at]) || at + 1 >= all.count || digit(all[at + 1]) == nil { break }
                at += 1
            }
            if digits.isEmpty || hasSpace && count != 4 { break }
            guard let value = Decimal(string: digits), parts == 0 || value < 10_000 else { return nil }
            let unit = at < all.count ? units[all[at]] : nil
            if at < all.count, ".．".contains(all[at]) { return nil }
            if parts > 0, count < 4 { isShort = true }
            guard let unit else {
                guard parts > 0 else { return nil }
                total += value; plain += digits; parts += 1; i = at
                break
            }
            // Units only get smaller.
            if let last, unit >= last { return nil }
            total += value * unit; plain += digits + String(all[at])
            last = unit; parts += 1; i = at + 1
        }
        // "1万5千" goes on with a unit that isn't known here.
        guard parts > 1, i >= all.count || !"千百十천백십".contains(all[i]) else { return nil }
        guard isShort else { return (plain, i) }
        let digits = NSDecimalNumber(decimal: total).stringValue
        var grouped = ""
        for (n, c) in digits.enumerated() { if n > 0, (digits.count - n) % 3 == 0 { grouped.append(",") }; grouped.append(c) }
        return (grouped, i)
    }
}
