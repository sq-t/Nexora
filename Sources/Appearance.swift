import SwiftUI

let accent = Color(red: 0.52, green: 0.34, blue: 0.99)
let violet = Color(red: 0.73, green: 0.64, blue: 1)
let ice = Color(red: 0.47, green: 0.84, blue: 1)
let space = Color(red: 0.052, green: 0.055, blue: 0.084)
let card = Color(red: 0.094, green: 0.098, blue: 0.146)
let muted = Color(red: 0.66, green: 0.675, blue: 0.76)
let hairline = Color.white.opacity(0.085)
let positive = Color(red: 0.34, green: 0.85, blue: 0.69)
let danger = Color(red: 1, green: 0.47, blue: 0.51)

struct Panel<Content: View>: View {
  typealias Action = (title: String, symbol: String, perform: () -> Void)
  let title: String
  let symbol: String
  let action: Action?
  let content: Content
  init(_ title: String, _ symbol: String, action: Action? = nil, @ViewBuilder body: () -> Content) {
    self.title = title
    self.symbol = symbol
    self.action = action
    content = body()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 15) {
      HStack {
        Label {
          Text(title).font(.system(size: 14, weight: .semibold))
        } icon: {
          Image(systemName: symbol).foregroundStyle(ice).frame(width: 18)
        }.accessibilityAddTraits(.isHeader)
        if let action {
          Spacer()
          Button(action: action.perform) {
            Label(action.title,systemImage:action.symbol).font(.callout.weight(.medium))
          }.buttonStyle(.borderless).foregroundStyle(violet).actionCursor()
        }
      }
      content
    }
    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
    .background(card, in: RoundedRectangle(cornerRadius: 15))
    .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(hairline).allowsHitTesting(false) }
  }
}

struct CommandStyle: ButtonStyle {
  enum Kind { case primary, secondary, stop }
  let kind: Kind
  @Environment(\.isEnabled) private var enabled
  init(_ kind: Kind = .secondary) { self.kind = kind }
  func makeBody(configuration: Configuration) -> some View {
    let fill = kind == .primary ? Color(red: 0.44, green: 0.265, blue: 0.94)
      : kind == .stop ? danger.opacity(0.12) : Color.white.opacity(0.065)
    let edge = kind == .stop ? danger.opacity(0.27) : Color.white.opacity(0.09)
    let shape = RoundedRectangle(cornerRadius: 9)
    return configuration.label
      .font(.system(size: 13, weight: .medium)).lineLimit(1)
      .padding(.horizontal, 13).frame(height: 33)
      .foregroundStyle(kind == .stop ? danger : Color.white.opacity(0.96))
      .background(fill, in: shape)
      .overlay { shape.strokeBorder(edge) }
      .contentShape(Rectangle())
      .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.72 : 1)
  }
}

struct FormField<Content: View>: View {
  let name: String
  let content: Content
  init(_ name: String, @ViewBuilder content: () -> Content) {
    self.name = name
    self.content = content()
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(name).font(.callout.weight(.medium)).foregroundStyle(muted)
      content.accessibilityLabel(name)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
}

struct Brand: View {
  private static let mark = Bundle.main.url(forResource: "Mark", withExtension: "png")
    .flatMap { NSImage(contentsOf: $0) }
  var body: some View {
    HStack(spacing: 9) {
      if let image = Self.mark {
        Image(nsImage: image).resizable().frame(width: 44, height: 44).accessibilityHidden(true)
      }
      Text("Nexora").font(.system(size: 23, weight: .bold, design: .rounded))
    }
  }
}

// An illustration of one local router and its possible destinations, not live traffic.
struct RoutingArt: View {
  var body: some View {
    GeometryReader { box in
      let w = box.size.width
      let h = box.size.height
      let hub = CGPoint(x: w * 0.43, y: h * 0.5)
      let colors = [ice, violet, positive]
      let points = [CGPoint(x: w * 0.79, y: h * 0.21), CGPoint(x: w * 0.89, y: h * 0.5),
                    CGPoint(x: w * 0.79, y: h * 0.79)]
      ZStack {
        Canvas { context, size in
          for x in stride(from: 8.0, to: size.width, by: 14.0) {
            for y in stride(from: 8.0, to: size.height, by: 14.0) {
              context.fill(Path(ellipseIn: CGRect(x:x,y:y,width:1.4,height:1.4)), with:.color(.white.opacity(0.13 * x / w)))
            }
          }
          for (i, point) in points.enumerated() {
            var cable = Path()
            cable.move(to: CGPoint(x: 0, y: point.y))
            cable.addCurve(to: hub, control1: CGPoint(x: w*0.29, y:point.y), control2: CGPoint(x:w*0.2,y:hub.y))
            cable.addCurve(to: point, control1: CGPoint(x:w*0.65,y:hub.y), control2: CGPoint(x:w*0.55,y:point.y))
            let line = GraphicsContext.Shading.linearGradient(
              Gradient(colors:[.clear, colors[i].opacity(0.5), colors[i]]),
              startPoint:.zero, endPoint:CGPoint(x:w*0.82,y:0))
            context.stroke(cable, with:line, lineWidth:1.5)
          }
        }
        ForEach(0..<3) { index in
          Image(systemName: ["lock.shield.fill", "globe", "arrow.up.right"][index])
            .font(.system(size: 13,weight:.semibold)).foregroundStyle(colors[index])
            .frame(width: 31, height: 31).background(space.opacity(0.88),in:Circle())
            .overlay(Circle().stroke(colors[index].opacity(0.45))).position(points[index])
        }
        Image(systemName:"arrow.triangle.branch").font(.system(size:21,weight:.semibold))
          .frame(width:48,height:48).background(LinearGradient(colors:[accent, Color.indigo], startPoint:.topLeading,endPoint:.bottomTrailing),in:Circle())
          .overlay(Circle().stroke(.white.opacity(0.3)))
          .background(Circle().fill(accent.opacity(0.24)).frame(width:64,height:64))
          .shadow(color:accent.opacity(0.6),radius:16).position(hub)
      }
    }.accessibilityHidden(true).allowsHitTesting(false)
  }
}

private struct InputChrome: ViewModifier {
  @FocusState private var focused: Bool
  func body(content: Content) -> some View {
    content.textFieldStyle(.plain).focused($focused)
      .padding(.horizontal, 10).frame(height: 33)
      .background(space.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
      .overlay {
        RoundedRectangle(cornerRadius: 8).strokeBorder(focused ? accent : hairline,
          lineWidth: focused ? 1.5 : 1).allowsHitTesting(false)
      }
  }
}
extension View {
  func inputChrome() -> some View { modifier(InputChrome()) }
}
