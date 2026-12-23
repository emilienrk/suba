import SwiftUI
import WidgetKit

@main
struct SubaWidgets: WidgetBundle {
    var body: some Widget {
        AnswerActivityWidget()
        DictationActivityWidget()
        QuickWidget()
        QuickCircle()
        QuickControl<NewConversationIntent>()
        QuickControl<DictateIntent>()
        QuickControl<SendPhotoIntent>()
    }
}
