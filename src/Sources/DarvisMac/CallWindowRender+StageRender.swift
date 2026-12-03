import AppKit
import SwiftUI
import DarvisCore
import DarvisUI

@MainActor
struct DesktopStage<Column: View>: View {
    let framed: Bool
    let column: Column

    init(framed: Bool, @ViewBuilder column: () -> Column) { self.framed = framed; self.column = column() }

    private let items: [(String, String, String)] = [("로지텍 MX Keys S", "키보드 · 무선", "139,000"), ("앤커 USB-C 허브 7in1", "허브", "42,900"),
                                                    ("삼성 T7 SSD 1TB", "외장 SSD", "128,000"), ("벨킨 맥세이프 충전기", "충전기", "59,000"),
                                                    ("로지텍 MX Master 3S", "마우스", "119,000"), ("샌디스크 익스트림 1TB", "외장 SSD", "109,000")]

    var body: some View {
        ZStack(alignment: .topLeading) {
            RadialGradient(colors: [Color(red: 0.23, green: 0.29, blue: 0.39), Color(red: 0.11, green: 0.14, blue: 0.2), Color(red: 0.07, green: 0.08, blue: 0.11)],
                           center: UnitPoint(x: 0.7, y: 1.2), startRadius: 0, endRadius: 1100)
            browser.offset(x: 70, y: 70)
            HStack(spacing: 18) {
                Text("Safari").fontWeight(.semibold)
                Text("파일"); Text("편집"); Text("보기")
                Spacer()
                Text("10월 8일 (수) 오후 3:12").foregroundStyle(Color(white: 0.82))
            }
            .font(.system(size: 13)).foregroundStyle(Color(white: 0.92))
            .padding(.horizontal, 14).frame(width: 1280, height: 30).background(Color(red: 0.04, green: 0.045, blue: 0.06).opacity(0.85))
            if framed { CallScreenFrameView().frame(width: 1280, height: 770).offset(y: 30) }
            column
                .offset(x: 1280 - 380 - 14 - CallShellMetrics.margin, y: 50 - CallShellMetrics.margin)
        }
        .frame(width: 1280, height: 800, alignment: .topLeading)
        .clipped()
    }

    private var browser: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                ForEach([Color(red: 1, green: 0.37, blue: 0.34), Color(red: 1, green: 0.74, blue: 0.18), Color(red: 0.16, green: 0.78, blue: 0.25)], id: \.self) {
                    Circle().fill($0).frame(width: 12, height: 12)
                }
                Text("cart.coupang.com/cartView").font(.system(size: 12)).foregroundStyle(.gray)
                    .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 7).fill(.white)).padding(.leading, 20)
            }
            .padding(.horizontal, 14).frame(height: 40).background(Color(red: 0.914, green: 0.914, blue: 0.933))
            Text("장바구니 (6)").font(.system(size: 18, weight: .semibold)).padding(.horizontal, 22).padding(.top, 18).padding(.bottom, 10)
            VStack(spacing: 8) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    HStack(spacing: 12) {
                        RoundedRectangle(cornerRadius: 8).fill(LinearGradient(colors: [Color(white: 0.87), Color(white: 0.79)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(item.0).font(.system(size: 13))
                            Text(item.1).font(.system(size: 11)).foregroundStyle(.gray)
                        }
                        Spacer()
                        Text(item.2 + "원").font(.system(size: 14, weight: .semibold))
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(RoundedRectangle(cornerRadius: 10).fill(.white))
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(framed && index == 2 ? Color(red: 0.44, green: 0.55, blue: 1) : Color(white: 0.9), lineWidth: framed && index == 2 ? 2 : 1))
                }
            }
            .padding(.horizontal, 22)
            Spacer()
        }
        .foregroundStyle(Color(red: 0.106, green: 0.11, blue: 0.133))
        .frame(width: 820, height: 640)
        .background(Color(red: 0.965, green: 0.965, blue: 0.973))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .compositingGroup()
        .shadow(color: .black.opacity(0.5), radius: 40, y: 30)
    }
}

@MainActor
enum AppPreviewRenderFixture {
    static func image() -> CGImage? {
        let page = VStack(alignment: .leading, spacing: DarvisSpace.section.value) {
            Text("가계부").font(.system(size: 44, weight: .bold))  // design-ok:
            Text("이번 달 합계 · 412,300원").font(.system(size: 30))  // design-ok:
            ForEach(["점심 · 9,000원", "택시 · 14,800원", "책 · 22,500원", "장보기 · 61,000원"], id: \.self) { row in
                Text(row).font(.system(size: 26))  // design-ok:
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .darvisPadding(.regular)
                    .background(RoundedRectangle(cornerRadius: DarvisRadius.control.value).fill(Color.gray.opacity(0.12)))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Color.black)
        .padding(60)  // design-ok:
        .frame(width: AppPreviewSnapshots.size.width, height: AppPreviewSnapshots.size.height, alignment: .topLeading)
        .background(Color.white)
        let renderer = ImageRenderer(content: page)
        renderer.scale = 1
        return renderer.cgImage
    }
}
