/// Release versions like "0.2.0" or "v1.10.3": numeric parts compared in order, missing parts are 0.
public enum Version {
    public static func parts(_ v: String) -> [Int] {
        let s = v.hasPrefix("v") || v.hasPrefix("V") ? String(v.dropFirst()) : v
        return s.split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
    /// True when `a` is a later release than `b`.
    public static func newer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }
}
