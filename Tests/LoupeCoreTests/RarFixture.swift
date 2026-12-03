import Foundation

/// RAR 6.23, maximum compression: RAR4 independent members and RAR5 solid.
enum RarFixture {
    static func write(version: Int = 5, solid: Bool = false) throws -> URL {
        let encoded: String
        switch (version, solid) {
        case (4, true):
            encoded = """
            UmFyIRoHADvQcwgADQAAAAAAAAABDnSAkDEAiwAAAGQMAAADdzGRkY+Ne10dNQwApIEAAHBhZ2VzXDAxLnBuZwCwbghICdHZEL4Jd5knHdVEZbdD
            YayQYqaj2gnCJwwZchqdRQYLZmj4KzbtGy+JPgTJr0E//QaazavHdLQz77/TLZ4z+DLZDPDMMzhkjxQv2nzfCFcSsrdP96vWb+ez55kQW1qvybnn
            jwePRryWVUO8gBK2UYd5ACxJpAd5ACi2OMSOvLHmbB5l4Y1dMEu/2Bd7dJCSQAAgAAAAZAwAAAOkh92Sj417XR01GwCkgQAAcGFnZXNc6ZuqMDIu
            cG5nAJbQBOowMgAucG5nALCPDEj/oazkVUO8gBK2UYd5ACxJpAd5ACi3bnZE0/eX9hr2ACKVdJCQLgAKAAAACgAAAANk2Ziej417XR01CQCkgQAA
            bm90ZXMudHh0ALCuD0iTbqPr0TadiPaAxD17AEAHAA==
            """
        case (4, false):
            encoded = """
            UmFyIRoHAM+QcwAADQAAAAAAAADhlHQgkDEAfgAAAGQMAAADdzGRkY+Ne10dNQwApIEAAHBhZ2VzXDAxLnBuZwCwbghICZFZC+ST
            VkiLVEZN0GDZipqO6CaIiNmG8IbM0eCs27R468CZNWCf7BprwVFloZ73qZb3GfuA/QzhmGZhSadtl5kXY2Ug6k6/5GF03y7vmgag
            KOSu5ZZ9rbgUcR/6FeQAQrP7hXkAEYovgFeQARFcxJDrlRYnhxFmMPSW2/pAEb50IJJAAH4AAABkDAAAA6SH3ZKPjXtdHTUbAKSB
            AABwYWdlc1zpm6owMi5wbmcAltAE6jAyAC5wbmcAsI8MSA2RWMvkjoKIQHkFDyQQChgSkCpsIQUKqLIYKOFmHDzBgxIwIUNqCf1A
            ymCkBVk73vM53sZ+wH5HYZ07sqy0utvti7HSVDsVsHkaZVaHuM0jkJBzW4MMQOb8iujP/QvyACVZ/cL8gAnFH8AvyACYssmsV6Nj
            K4cRKCj0nNj0gGtYdCCQLgAKAAAACgAAAANk2Ziej417XR0wCQCkgQAAbm90ZXMudHh0ALCuD0hUd28gcGFnZXMuxD17AEAHAA==
            """
        case (5, _):
            encoded = """
            UmFyIRoHAQAJ78hvCwEFBwQGAQGAgIAAUEfRBCoCAwuFAQTkGKSDAncxkZGAHQEMcGFnZXMvMDEucG5nCgMTTpcJa0VLIxzBGYIn
            V2Uj+CX50sItcY0u3wdh3SwaOx3GehhMYTQ0nB3DTYNDNmaPgrNu0bL4k+BMmrJgrJqovgX1+fff6ctzx38HLcD9+8ff7M9F1dio
            AC6GD97dJd2nRb+rXRFWW2oPxadUUItPSHAyc7BHInHg5UNkIMhNUDBZIeviyDwRzZPHybeAtt95KS0CAwubAATkGKSDAqSH3ZLA
            HQEPcGFnZXMv6ZuqMDIucG5nCgMTTpcJazHoJBxHBRjDQ15MnOwRyJx4OVDZCDITfulK5VM3fhp7zoOBJwIDC4sABIoApIMCZNmY
            nsAdAQlub3Rlcy50eHQKAxNOlwlrNCAmHEcVCGv/wn3057/FHXdWUQMFBAA=
            """
        default: preconditionFailure("Expected RAR4 or RAR5")
        }
        let data = Data(base64Encoded: encoded, options: .ignoreUnknownCharacters)!
        return try ZipFixture.write(data, name: "Book.cbr")
    }
}
