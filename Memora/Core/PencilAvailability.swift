//
//  PencilAvailability.swift
//  Memora
//
//  Whether an Apple Pencil can be attached to this device at all.
//
//  This is a hardware fact, not a preference, and three places need the same
//  answer: the canvas, which must never be left in a state nothing can write
//  in, and the toolbar and Settings, which both hide controls that would have
//  nothing on the other side of them.
//

import UIKit

@MainActor
enum PencilAvailability {

    /// No iPhone pairs an Apple Pencil. On that idiom "Only draw with Apple
    /// Pencil" is therefore not a preference — it is a page nothing can write
    /// on — so the canvas has to ignore it rather than honour it.
    ///
    /// Mac Catalyst is handled at compile time by the callers, where the
    /// pointer already draws.
    static var canAttachApplePencil: Bool {
        UIDevice.current.userInterfaceIdiom == .pad
    }
}
