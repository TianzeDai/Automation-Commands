// 自动化指令 · SchedulePhase

import AppKit
import ApplicationServices
import Combine
import Foundation
import IOKit
import Security
import SwiftUI
import UserNotifications

enum SchedulePhase {
    case idle
    case waitingForIdle
    case extracting
    case organizing
}
