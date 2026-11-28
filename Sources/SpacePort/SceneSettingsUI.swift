// SPDX-License-Identifier: GPL-3.0-only
// Copyright (C) 2026 LayoutKeeper contributors
import AppKit
import SwiftUI
import UniformTypeIdentifiers
import LayoutCore

/// Settings → 场景: the list, run buttons, and the editor.
struct SceneSettings: View {
    @ObservedObject var model: Model
    @ObservedObject var controller: SceneController
    @State private var editing: LayoutScene?
    @State private var deleting: LayoutScene?
    var body: some View {
        Form {
            Section {
                if let problem=controller.loadProblem {
                    Label(problem,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                }
                if controller.scenes.isEmpty {
                    Text(lk("场景可以一次打开、退出一组应用，再把窗口摆成保存的布局。")).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal:false,vertical:true)
                }
                ForEach(controller.scenes) { scene in
                    HStack {
                        VStack(alignment:.leading,spacing:2) {
                            Text(scene.name)
                            Text(scene.summary).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button(lk("运行")) { controller.run(scene,reason:"settings") }.disabled(controller.blockReason() != nil)
                        Button(lk("编辑")) { editing=scene }
                        Button { deleting=scene } label: { Image(systemName:"trash") }.buttonStyle(.borderless).help(lk("删除"))
                    }
                }
                HStack {
                    Button(lk("新建场景")) { editing=LayoutScene(name:"") }.disabled(controller.loadProblem != nil)
                    Spacer()
                    if controller.undoRecord != nil { Button(lk("回到运行场景之前")) { controller.undoLast() }.disabled(controller.blockReason() != nil) }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item:$editing) { scene in
            SceneEditor(model:model,scene:scene,save:{ controller.save($0); editing=nil },cancel:{ editing=nil })
        }
        .confirmationDialog(lk("删除场景「%@」？",deleting?.name ?? ""),isPresented:Binding(get:{ deleting != nil },set:{ if !$0 { deleting=nil } })) {
            Button(lk("删除"),role:.destructive) { if let d=deleting { controller.delete(d.id) }; deleting=nil }
        }
        .onAppear { model.reloadLibrary() }
    }
}

/// One choice in 「窗口摆放」.
struct SceneLayoutOption: Hashable, Identifiable {
    var id: String { "\(layout.kind.rawValue)|\(layout.screen ?? "")|\(layout.id ?? "")" }
    var layout: SceneLayout
    var title: String
}

struct SceneEditor: View {
    @ObservedObject var model: Model
    @State var scene: LayoutScene
    var save: (LayoutScene) -> Void
    var cancel: () -> Void

    var layoutOptions: [SceneLayoutOption] {
        var out=[SceneLayoutOption(layout:.none,title:lk("不摆放"))]
        guard let library=model.screenLibrary else { return out }
        for screen in model.savedScreens where !Model.isUnsaved(screen) {
            out.append(SceneLayoutOption(layout:SceneLayout(kind:.current,screen:screen.key),title:lk("%@：保存的布局",screen.name)))
            out.append(SceneLayoutOption(layout:SceneLayout(kind:.live,screen:screen.key),title:lk("%@：上次拔掉前的位置",screen.name)))
            for named in library.namedLayouts(screen.key) {
                out.append(SceneLayoutOption(layout:SceneLayout(kind:.named,screen:screen.key,id:named.url.deletingPathExtension().lastPathComponent),title:"\(screen.name)：\(named.name)"))
            }
        }
        if scene.layout.kind != .none && !out.contains(where:{ $0.layout==scene.layout }) {
            out.append(SceneLayoutOption(layout:scene.layout,title:lk("找不到这个布局")))
        }
        return out
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(scene.name.isEmpty ? lk("新建场景") : scene.name).font(.headline)
            Form {
                TextField(lk("名称"),text:$scene.name)
                AppList(title:lk("要打开的应用"),apps:$scene.openApps)
                AppList(title:lk("要退出的应用"),apps:$scene.quitApps)
                Picker(lk("窗口摆放"),selection:$scene.layout) {
                    ForEach(layoutOptions) { Text($0.title).tag($0.layout) }
                }
                Picker(lk("接上屏幕时"),selection:$scene.trigger) {
                    ForEach(SceneTriggerMode.allCases,id:\.self) { Text($0.title).tag($0) }
                }
                if scene.trigger != .off {
                    Picker(lk("屏幕"),selection:Binding(get:{ scene.triggerScreens.first ?? "" },set:{ scene.triggerScreens=$0.isEmpty ? [] : [$0] })) {
                        Text(lk("选一块屏幕")).tag("")
                        ForEach(model.savedScreens) { Text($0.name).tag($0.key) }
                    }
                    Text(lk("接上这块屏时，用这个场景代替窗口恢复。同一块屏一分钟内只运行一次。"))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    if scene.trigger == .auto && !scene.quitApps.isEmpty {
                        Text(lk("自动运行时也会退出上面列的应用。")).font(.caption).foregroundStyle(.orange).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Text(lk("退出应用用的是正常退出，有没保存的文档时应用会自己问你。"))
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            }
            .formStyle(.grouped)
            if let problem=scene.problems.first { Text(problem).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button(lk("取消"),action:cancel).keyboardShortcut(.cancelAction)
                Button(lk("保存")) { save(scene) }.keyboardShortcut(.defaultAction).disabled(!scene.problems.isEmpty)
            }
        }
        .padding(16)
        .frame(width:520,height:560)
    }
}

/// Apps by bundle ID, added from an Open panel in /Applications.
struct AppList: View {
    var title: String
    @Binding var apps: [String]
    var body: some View {
        Section(title) {
            ForEach(apps,id:\.self) { b in
                HStack {
                    Text(SceneController.appName(b))
                    if SceneController.appURL(b) == nil { Text(lk("没有安装")).font(.caption).foregroundStyle(.red) }
                    Spacer()
                    Button { apps.removeAll{ $0==b } } label: { Image(systemName:"minus.circle") }.buttonStyle(.borderless).help(lk("移除"))
                }
            }
            Button(lk("添加应用…")) { add() }
        }
    }
    private func add() {
        let panel=NSOpenPanel()
        panel.allowedContentTypes=[.application]; panel.allowsMultipleSelection=true; panel.canChooseDirectories=false
        panel.directoryURL=URL(fileURLWithPath:"/Applications")
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            guard let b=Bundle(url:url)?.bundleIdentifier,b != Bundle.main.bundleIdentifier,!apps.contains(b) else { continue }
            apps.append(b)
        }
    }
}
