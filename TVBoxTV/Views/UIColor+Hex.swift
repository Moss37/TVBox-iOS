import UIKit

extension UIColor {
    convenience init(hex: String) {
        let s = hex.trimmingCharacters(in: .alphanumerics.inverted)
        var i: UInt64 = 0; Scanner(string: s).scanHexInt64(&i)
        let a, r, g, b: UInt64
        switch s.count {
        case 6: (a,r,g,b) = (255,i>>16,(i>>8)&0xFF,i&0xFF)
        case 8: (a,r,g,b) = (i>>24,(i>>16)&0xFF,(i>>8)&0xFF,i&0xFF)
        default: (a,r,g,b) = (255,0,0,0)
        }
        self.init(red: CGFloat(r)/255, green: CGFloat(g)/255, blue: CGFloat(b)/255, alpha: CGFloat(a)/255)
    }
}
