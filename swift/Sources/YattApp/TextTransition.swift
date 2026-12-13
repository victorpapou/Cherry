import SwiftUI

// Текстовый переход из WWDC24 «Create custom visual effects with SwiftUI» (глава Text transitions):
// каждая буква появляется по очереди — с блюром, прозрачностью и пружиной по вертикали.
// Отличие от примера Apple: анимируется весь текст, без выделенных фрагментов.

/// Рисует текст и анимирует появление каждой буквы. Время `elapsedTime` анимируется системой
/// (`Animatable`), а пружину по буквам считает сам рендерер.
struct AppearanceEffectRenderer: TextRenderer, Animatable {
    /// Сколько времени прошло с начала анимации.
    var elapsedTime: TimeInterval
    /// Сколько анимируется одна буква.
    var elementDuration: TimeInterval
    /// Сколько длится вся анимация.
    var totalDuration: TimeInterval

    var spring: SwiftUI.Spring { .snappy(duration: elementDuration - 0.05, extraBounce: 0.4) }

    var animatableData: Double {
        get { elapsedTime }
        set { elapsedTime = newValue }
    }

    init(elapsedTime: TimeInterval, elementDuration: Double = 0.35, totalDuration: TimeInterval) {
        self.elapsedTime = min(elapsedTime, totalDuration)
        self.elementDuration = min(elementDuration, totalDuration)
        self.totalDuration = totalDuration
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        for run in layout.flattenedRuns {
            let delay = elementDelay(count: run.count)
            for (index, slice) in run.enumerated() {
                // Когда текущая буква начинает анимироваться относительно старта.
                let timeOffset = TimeInterval(index) * delay
                let elementTime = max(0, min(elapsedTime - timeOffset, elementDuration))
                // Копия контекста: буквы не влияют друг на друга.
                var copy = context
                draw(slice, at: elementTime, in: &copy)
            }
        }
    }

    func draw(_ slice: Text.Layout.RunSlice, at time: TimeInterval, in context: inout GraphicsContext) {
        let progress = time / elementDuration
        let opacity = UnitCurve.easeIn.value(at: 1.4 * progress)
        let blurRadius = slice.typographicBounds.rect.height / 16 * UnitCurve.easeIn.value(at: 1 - progress)
        let translationY = spring.value(fromValue: -slice.typographicBounds.descent, toValue: 0, initialVelocity: 0, time: time)

        context.translateBy(x: 0, y: translationY)
        context.addFilter(.blur(radius: blurRadius))
        context.opacity = opacity
        context.draw(slice, options: .disablesSubpixelQuantization)
    }

    /// Пауза между стартами двух соседних букв, чтобы уложиться в `totalDuration`.
    func elementDelay(count: Int) -> TimeInterval {
        let count = TimeInterval(count)
        let remainingTime = totalDuration - count * elementDuration
        return max(remainingTime / (count + 1), (totalDuration - elementDuration) / count)
    }
}

extension Text.Layout {
    var flattenedRuns: some RandomAccessCollection<Text.Layout.Run> {
        self.flatMap { line in line }
    }
}

struct TextTransition: Transition {
    static var properties: TransitionProperties { TransitionProperties(hasMotion: true) }

    func body(content: Content, phase: TransitionPhase) -> some View {
        // 0,4 с: статус должен дописаться до подмены содержимого волной (присед кнопки — 0,45 с),
        // иначе в кадре волны застревал полупереход.
        let duration = Motion.Time.slow
        let elapsedTime = phase.isIdentity ? duration : 0
        let renderer = AppearanceEffectRenderer(elapsedTime: elapsedTime, elementDuration: Motion.Time.normal, totalDuration: duration)

        content.transaction { transaction in
            // Время анимации идёт линейно, а пружины по буквам считает рендерер.
            if !transaction.disablesAnimations {
                transaction.animation = .linear(duration: duration)
            }
        } body: { view in
            view.textRenderer(renderer)
        }
    }
}
