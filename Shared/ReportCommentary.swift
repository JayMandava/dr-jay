struct ReportCommentary: Sendable {
    struct Detail: Sendable {
        let label: String
        let value: String
    }

    let assessment: String
    let roast: String
    let action: String
    var detail: Detail? = nil
}
