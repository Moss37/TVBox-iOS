import Foundation

extension Date {
    var displayString: String {
        let f = DateFormatter(); f.dateFormat = "MM/dd HH:mm"
        return f.string(from: self)
    }
}
