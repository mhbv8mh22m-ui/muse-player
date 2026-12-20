import SwiftUI

/// Launch animation: Muse pops in inside the glowing ring,
/// the play triangle lights up, slogan fades in, then dissolves.
struct SplashView: View {
    @State private var ringScale: CGFloat = 0.6
    @State private var ringOpacity = 0.0
    @State private var avatarScale: CGFloat = 0.3
    @State private var playGlow = 0.0
    @State private var textOpacity = 0.0
    @State private var spin = 0.0
    @State private var walkOffset = CGSize.zero
    @State private var walking = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            RadialGradient(colors: [Theme.amber.opacity(0.25), .clear],
                           center: .center, startRadius: 10, endRadius: 320)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                ZStack {
                    Circle()
                        .strokeBorder(
                            AngularGradient(
                                colors: [Theme.amber, Theme.amberDeep,
                                         .white.opacity(0.6), Theme.amber],
                                center: .center),
                            lineWidth: 3)
                        .frame(width: 190, height: 190)
                        .rotationEffect(.degrees(spin))
                        .shadow(color: Theme.amber.opacity(0.8), radius: 24)
                        .scaleEffect(ringScale)
                        .opacity(ringOpacity)

                    AvatarVideoView(fixedMood: walking ? "avatar-playing" : "avatar")
                        .frame(width: 150, height: 150)
                        .clipShape(Circle())
                        .scaleEffect(avatarScale)
                        .offset(walkOffset)

                    Image(systemName: "play.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(Theme.amberGradient)
                        .shadow(color: Theme.amber.opacity(playGlow), radius: 18)
                        .offset(x: 62, y: 62)
                        .opacity(playGlow)
                }

                VStack(spacing: 8) {
                    Text("MUSE")
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                        .tracking(8)
                    Text("光影之间 · 发现好电影")
                        .font(.subheadline)
                        .foregroundStyle(Theme.amber)
                        .tracking(4)
                }
                .opacity(textOpacity)
            }
        }
        .onAppear {
            withAnimation(.spring(response: 0.7, dampingFraction: 0.65)) {
                ringScale = 1
                ringOpacity = 1
                avatarScale = 1
            }
            withAnimation(.linear(duration: 3).repeatForever(autoreverses: false)) {
                spin = 360
            }
            withAnimation(.easeIn(duration: 0.5).delay(0.55)) {
                playGlow = 1
            }
            withAnimation(.easeIn(duration: 0.6).delay(0.8)) {
                textOpacity = 1
            }
            // Walk out of the icon and climb onto the MUSE letters.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                walking = true
                withAnimation(.easeInOut(duration: 0.9)) {
                    walkOffset = CGSize(width: 30, height: 150)
                    avatarScale = 0.55
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.9) {
                walking = false
                withAnimation(.spring(response: 0.4, dampingFraction: 0.6)) {
                    walkOffset = CGSize(width: 30, height: 138)
                }
            }
        }
    }
}
