enum PilotStartPage {
    static let fragment = render([:])
    static func render(_ assets: [String: String]) -> String {
        #"""
        <style id="startStyle">\#(assets["start.css"] ?? css)</style>
        \#(assets["start.html"] ?? html)
        <script>\#(assets["start.js"] ?? js)</script>
        """#
    }
    private static let css = String(decoding: PackageResources.start_css, as: UTF8.self)
    private static let html = String(decoding: PackageResources.start_html, as: UTF8.self)
    private static let js = String(decoding: PackageResources.start_js, as: UTF8.self)
}
