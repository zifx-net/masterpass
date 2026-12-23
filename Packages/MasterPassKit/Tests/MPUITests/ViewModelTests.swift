import Foundation
import Testing
import MPApplication
import MPDomain
import MPOTP
@testable import MPUI

@MainActor
@Suite struct AppModelTests {
    @Test func onboardingThenUnlockedWithKit() async {
        let h = Harness()
        await h.app.start()
        #expect(h.app.phase == .onboarding)
        await h.app.createVault(password: "short", confirm: "short")
        #expect(h.app.unlockMessage == "主密码至少 8 个字符")
        await h.app.createVault(password: "password123", confirm: "password123")
        #expect(h.app.phase == .unlocked)
        #expect(h.app.pendingKit != nil)
    }

    @Test func lockAndWrongPassword() async {
        let h = Harness()
        _ = await h.unlocked()
        await h.app.lock()
        #expect(h.app.phase == .locked)
        #expect(h.app.context == nil)
        await h.app.unlock(password: "nope")
        #expect(h.app.phase == .locked)
        #expect(h.app.unlockMessage == "密码不正确")
        await h.app.unlock(password: "password123")
        #expect(h.app.phase == .unlocked)
    }

    @Test func backgroundKeepsSessionByDefaultAndLocksWhenConfigured() async {
        let h = Harness()
        let ctx = await h.unlocked()
        // Default lockOnBackground is false: quick app switch keeps vault unlocked with privacy cover.
        #expect(!ctx.settings.lockOnBackground)
        await h.app.sceneEnteredBackground()
        #expect(h.app.privacyCover)
        #expect(h.app.phase == .unlocked)
        await h.app.sceneBecameActive()
        #expect(!h.app.privacyCover)
        #expect(h.app.phase == .unlocked)

        // When user explicitly enables lockOnBackground, entering background locks immediately.
        await ctx.updateSettings { $0.lockOnBackground = true }
        await h.app.sceneEnteredBackground()
        #expect(h.app.privacyCover)
        #expect(h.app.phase == .locked)
    }

    @Test func clipboardUsesExpiration() async {
        let h = Harness()
        let ctx = await h.unlocked()
        ctx.copy("abc", label: "密码")
        #expect(h.clipboard.copied.last?.1 == 60)
        #expect(h.app.hud.current?.text == "已拷贝密码，60 秒后清除")
    }

    @Test func unlockPurgesExpiredTrash() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let old = try await h.addLogin("Old", in: ctx)
        try await h.env.delete([old.id], in: ctx.session)
        await h.app.lock()
        h.clock.advance(TrashPolicy.retention + 1)
        await h.app.unlock(password: "password123")
        #expect(h.app.phase == .unlocked)
        let session = try #require(h.app.context?.session)
        #expect(try await h.env.list(.trash, in: session).isEmpty)
    }
}

@MainActor
@Suite struct LoginModelTests {
    @Test func listFavoritesAndSearchExcludesArchived() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let a = try await h.addLogin("Alpha", favorite: true, in: ctx)
        _ = try await h.addLogin("Beta", in: ctx)
        let list = LoginListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.map(\.title) == ["Alpha", "Beta"])
        #expect(list.favorites.map(\.id) == [a.id])

        await list.archive(a.id, cascade: .itemOnly)
        #expect(list.rows.map(\.title) == ["Beta"])
        let search = GlobalSearchModel(ctx: ctx)
        search.query = "alp"
        await search.run()
        #expect(search.results.isEmpty)
        #expect(h.app.hud.current?.hasUndo == true)
        await h.app.hud.performUndo()
        #expect(list.rows.count == 2)
    }

    /// Every tab shares this search: it finds all kinds, grouped in a fixed order, never archived items.
    @Test func globalSearchCoversAllKindsGroupedByKind() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        _ = try await h.addLogin("Acme Mail", in: ctx)
        try await h.env.save(Item(createdAt: h.clock.now, payload: .note(Note(title: "Acme notes"))),
                             secret: .note(NoteSecret(body: "x")), in: ctx.session)
        try await h.env.save(Item(createdAt: h.clock.now, payload: .totp(TOTPEntry(issuer: "Acme", account: "me"))),
                             secret: .totp(TOTPSecret(seed: Data("12345678901234567890".utf8))), in: ctx.session)
        let archived = try await h.addLogin("Acme Old", in: ctx)
        try await h.env.archive([archived.id], archive: true, cascade: .itemOnly, in: ctx.session)

        let search = GlobalSearchModel(ctx: ctx)
        #expect(!search.isSearching)
        search.query = "acme"
        await search.run()
        #expect(search.groups.map(\.label) == ["密码", "验证码", "笔记"])
        #expect(search.groups[0].rows.map(\.title) == ["Acme Mail"])
        search.query = "  "
        await search.run()
        #expect(search.results.isEmpty && !search.isSearching)
    }

    @Test func deleteMovesToTrashWithUndo() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let a = try await h.addLogin("Alpha", in: ctx)
        let list = LoginListModel(ctx: ctx)
        await list.delete(a.id)
        #expect(list.rows.isEmpty)
        let trash = TrashModel(ctx: ctx)
        await trash.load()
        #expect(trash.rows.count == 1)
        #expect(trash.daysRemaining(trash.rows[0]) == 30)
        await h.app.hud.performUndo()
        #expect(list.rows.count == 1)
    }

    @Test func editSavesAndTracksChanges() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let edit = LoginEditModel(id: nil, ctx: ctx)
        await edit.load()
        #expect(edit.password.count == 16)
        #expect(!edit.canSave)
        edit.title = "Site"
        edit.urls = ["example.com", ""]
        edit.fields = [.init(key: "PIN", value: "1234", isSecret: true)]
        #expect(edit.hasChanges)
        #expect(await edit.save())

        let list = LoginListModel(ctx: ctx)
        await list.load()
        let id = try #require(list.rows.first?.id)
        #expect(edit.savedID == id)
        let detail = LoginDetailModel(id: id, ctx: ctx)
        await detail.load()
        #expect(detail.login?.urls == ["example.com"])
        #expect(detail.secret == nil)                                   // not decrypted just by opening the page
        #expect(detail.fieldValue(detail.login!.fields[0]) == "••••••")
        #expect(detail.login?.fields[0].value == nil)
        await detail.toggleFieldReveal(detail.login!.fields[0].id)
        #expect(detail.fieldValue(detail.login!.fields[0]) == "1234")
        await detail.copy(field: detail.login!.fields[0])
        #expect(h.clipboard.copied.last?.0 == "1234")

        let reedit = LoginEditModel(id: id, ctx: ctx)
        await reedit.load()
        #expect(!reedit.hasChanges)
        reedit.password = "new-password"
        #expect(reedit.hasChanges)
        #expect(await reedit.save())
        let history = PasswordHistoryModel(id: id, ctx: ctx)
        await history.load()
        #expect(history.entries.count == 1)
    }

    @Test func revealWorksWithoutExtraPresenceWhileUnlocked() async throws {
        let h = Harness(presence: false)
        let ctx = await h.unlocked()
        let a = try await h.addLogin("Alpha", in: ctx)
        let d = LoginDetailModel(id: a.id, ctx: ctx)
        await d.load()
        await d.copyPassword()
        #expect(h.clipboard.copied.last?.0 == "pw")
        #expect(d.secret == nil)                                        // copying leaves nothing behind
        await d.toggleReveal()
        #expect(d.revealed && d.secret?.password == "pw")
        await d.toggleReveal()
        #expect(!d.revealed && d.secret == nil)
    }

    @Test func secretCustomFieldsAndNotesRevealIndependentlyAndExpire() async throws {
        let h = Harness(presence: false)
        let ctx = await h.unlocked()
        let edit = LoginEditModel(id: nil, ctx: ctx)
        await edit.load()
        edit.title = "Bank"
        edit.password = "main-pw"
        edit.notes = "recovery hint"
        edit.fields = [
            .init(id: "f-plain", key: "Branch", value: "Main St", isSecret: false),
            .init(id: "f-pin", key: "PIN", value: "9021", isSecret: true),
            .init(id: "f-key", key: "API Key", value: "sk-123", isSecret: true),
        ]
        #expect(await edit.save())
        let loginID = try #require(edit.savedID)

        let d = LoginDetailModel(id: loginID, ctx: ctx, secretTTL: .milliseconds(30))
        await d.load()
        let fields = try #require(d.login?.fields)
        let plain = try #require(fields.first { $0.id == "f-plain" })
        let pin = try #require(fields.first { $0.id == "f-pin" })
        let apiKey = try #require(fields.first { $0.id == "f-key" })

        #expect(d.fieldValue(plain) == "Main St")
        #expect(d.fieldValue(pin) == "••••••")
        #expect(d.fieldValue(apiKey) == "••••••")
        #expect(d.hasNotes && d.revealedNotes == nil)

        // Revealing one secret custom field does not reveal password, other secret fields, or notes.
        await d.toggleFieldReveal(pin.id)
        #expect(d.isFieldRevealed(pin.id) && d.fieldValue(pin) == "9021")
        #expect(!d.isFieldRevealed(apiKey.id) && d.fieldValue(apiKey) == "••••••")
        #expect(!d.revealed && d.revealedNotes == nil)

        // Hiding the last revealed field drops decrypted secret immediately.
        await d.toggleFieldReveal(pin.id)
        #expect(!d.isFieldRevealed(pin.id) && d.fieldValue(pin) == "••••••" && d.secret == nil)

        // Notes can be revealed and copied independently, then expire automatically after secretTTL.
        await d.toggleNotesReveal()
        #expect(d.notesRevealed && d.revealedNotes == "recovery hint" && !d.revealed)
        await d.copyNotes()
        #expect(h.clipboard.copied.last?.0 == "recovery hint")
        try await Task.sleep(for: .milliseconds(200))
        #expect(!d.notesRevealed && d.revealedNotes == nil && d.secret == nil)
    }

    /// Revealed plaintext is dropped after the timeout and when the page goes away (TECH §5.4).
    @Test func revealedSecretIsReleased() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let a = try await h.addLogin("Alpha", in: ctx)
        let d = LoginDetailModel(id: a.id, ctx: ctx, secretTTL: .milliseconds(30))
        await d.load()
        await d.toggleReveal()
        #expect(d.revealed && d.secret?.password == "pw")
        try await Task.sleep(for: .milliseconds(200))
        #expect(!d.revealed && d.secret == nil)

        await d.toggleReveal()
        d.releaseSecrets()
        #expect(!d.revealed && d.secret == nil && d.totp == nil)
    }

    @Test func lockReleasesContextAndSearchIndex() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        _ = try await h.addLogin("Alpha", in: ctx)
        let search = GlobalSearchModel(ctx: ctx)
        search.query = "alp"
        await search.run()
        #expect(await h.env.searchIndex.count == 1)

        await h.app.lock()
        #expect(h.app.context == nil)
        #expect(await h.env.searchIndex.count == 0)
        #expect(await !h.env.searchIndex.isBuilt)
    }

    @Test func updatingLoginTitleAndLifecycleBumpsItemsRevisionAndLockUnregisters() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let initialSubscribers = await h.env.events.subscriberCount
        #expect(initialSubscribers >= 1)

        let item = try await h.addLogin("Old Title", in: ctx)
        let list = LoginListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.map(\.title) == ["Old Title"])

        let revBeforeEdit = ctx.itemsRevision
        let edit = LoginEditModel(id: item.id, ctx: ctx)
        await edit.load()
        edit.title = "New Title"
        #expect(await edit.save())

        // Wait for the EventBus stream task to deliver `.itemsChanged` to VaultContext.
        for _ in 0..<40 where ctx.itemsRevision == revBeforeEdit {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ctx.itemsRevision > revBeforeEdit)

        await list.load()
        #expect(list.rows.map(\.title) == ["New Title"])

        let revBeforeArchive = ctx.itemsRevision
        try await h.env.archive([item.id], archive: true, cascade: .itemOnly, in: ctx.session)
        for _ in 0..<40 where ctx.itemsRevision == revBeforeArchive {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(ctx.itemsRevision > revBeforeArchive)

        await h.app.lock()
        for _ in 0..<40 where await h.env.events.subscriberCount >= initialSubscribers {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(await h.env.events.subscriberCount < initialSubscribers)
    }

    @Test func memoryWarningLocks() async throws {
        let h = Harness()
        _ = await h.unlocked()
        await h.app.memoryWarning()
        #expect(h.app.phase == .locked && h.app.context == nil)
    }

    /// TECH §5.6: returning to the foreground with a debugger attached locks the vault.
    @Test func debuggerAttachedLocksOnActivate() async throws {
        let h = Harness()
        _ = await h.unlocked()
        h.app.debuggerAttached = { true }
        await h.app.sceneBecameActive()
        #expect(h.app.phase == .locked && h.app.context == nil)
    }

    /// TECH §8: the device being locked by the user locks the vault.
    @Test func protectedDataUnavailableLocks() async throws {
        let h = Harness()
        _ = await h.unlocked()
        await h.app.protectedDataWillBecomeUnavailable()
        #expect(h.app.phase == .locked)
    }

    /// Bug: auto-lock (timeout / background) showed onboarding because the header read failed
    /// while the database was suspended. Locking an unlocked vault must always show the unlock screen.
    @Test func autoLockShowsUnlockScreenEvenIfHeaderUnreadable() async throws {
        let h = Harness()
        _ = await h.unlocked()
        await h.meta.setFailReads(true)
        for reason in [LockReason.timeout, .background, .manual] {
            await h.app.lock(reason: reason)
            #expect(h.app.phase == .locked)
            await h.meta.setFailReads(false)
            await h.app.unlock(password: "password123")
            #expect(h.app.phase == .unlocked)
            await h.meta.setFailReads(true)
        }
    }

    /// Bug 6: "立即锁定" stays locked while remaining in the foreground, then auto-prompts Face ID on next return.
    @Test func manualLockDoesNotAutoPromptInForegroundButAutoPromptsOnReturn() async throws {
        let h = Harness(faceID: true)
        _ = await h.unlocked()
        let bio = try #require(h.biometrics)
        let before = bio.prompts
        await h.app.lock(reason: .manual)
        await h.app.lockScreenAppeared()
        #expect(bio.prompts == before)               // stays locked while still in foreground
        #expect(h.app.phase == .locked)
        // Leaving and switching back to MasterPass automatically triggers Face ID.
        await h.app.sceneEnteredBackground()
        await h.app.sceneBecameActive()
        #expect(bio.prompts == before + 1)
        #expect(h.app.phase == .unlocked)
    }

    @Test func backgroundTimeoutLocksAndAutoPromptsFaceIDOnReturn() async throws {
        let h = Harness(faceID: true)
        _ = await h.unlocked()
        let bio = try #require(h.biometrics)
        let before = bio.prompts
        await h.app.sceneEnteredBackground()
        #expect(h.app.phase == .unlocked)
        h.clock.advance(TimeInterval(AutoLockInterval.fiveMinutes.rawValue) + 1)
        await h.app.sceneBecameActive()              // times out, locks, then auto-prompts Face ID
        #expect(bio.prompts == before + 1)
        #expect(h.app.phase == .unlocked)
    }

    /// Returning from background while locked auto-prompts Face ID once; cancel/failure does not loop on inactive/active.
    @Test func backgroundReturnAutoPromptsFaceIDWithoutLoopingOnCancel() async throws {
        let h = Harness(faceID: true)
        let ctx = await h.unlocked()
        await ctx.updateSettings { $0.lockOnBackground = true }
        let bio = try #require(h.biometrics)
        bio.outcome = .cancel
        await h.app.sceneEnteredBackground()
        #expect(h.app.phase == .locked)
        let before = bio.prompts
        await h.app.sceneBecameActive()
        #expect(bio.prompts == before + 1)           // automatic Face ID prompt on return
        #expect(h.app.phase == .locked)
        #expect(h.app.unlockMessage == nil)          // cancel is not a failure
        // System Face ID dismissal triggers inactive → active; must NOT loop.
        h.app.sceneBecameInactive()
        await h.app.sceneBecameActive()
        #expect(bio.prompts == before + 1)
        bio.outcome = .mismatch
        await h.app.unlockWithBiometrics()
        #expect(h.app.unlockMessage == "Face ID 未通过，请输入主密码")
        // Leaving to background and returning re-arms automatic Face ID.
        bio.outcome = .success
        await h.app.sceneEnteredBackground()
        await h.app.sceneBecameActive()
        #expect(h.app.phase == .unlocked)
    }

    @Test func deviceLockDoesNotPromptImmediatelyAndAutoPromptsOnReturn() async throws {
        let h = Harness(faceID: true)
        _ = await h.unlocked()
        let bio = try #require(h.biometrics)
        let before = bio.prompts
        // Simulate system auto-lock while the app is open in the foreground:
        // LockView mounts immediately and triggers lockScreenAppeared(), which MUST NOT pop up Face ID.
        await h.app.protectedDataWillBecomeUnavailable()
        #expect(h.app.phase == .locked)
        #expect(h.app.privacyCover)
        await h.app.lockScreenAppeared()
        #expect(bio.prompts == before)
        #expect(h.app.phase == .locked)

        // Even if scene becomes active before protected data is available, Face ID waits until ready.
        h.app.canPromptBiometrics = { false }
        await h.app.sceneBecameActive()
        #expect(bio.prompts == before)
        #expect(h.app.phase == .locked)

        h.app.canPromptBiometrics = { true }
        await h.app.protectedDataDidBecomeAvailable()
        #expect(bio.prompts == before + 1)
        #expect(h.app.phase == .unlocked)
    }

    @Test func globalSortAffectsLoginAllListWithoutChangingFavoritesOrder() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let b = try await h.addLogin("Bravo", favorite: true, in: ctx)
        h.clock.advance(10)
        _ = try await h.addLogin("Alpha", favorite: true, in: ctx)

        let list = LoginListModel(ctx: ctx)
        await list.load()
        #expect(ctx.settings.listSort == .name)
        #expect(list.favorites.map(\.title) == ["Alpha", "Bravo"])
        #expect(list.others.map(\.title) == ["Alpha", "Bravo"])

        // Editing Bravo advances its updatedAt, then switching global sort in Settings to updatedAt
        // reorders "全部" (others) immediately while keeping "收藏" (favorites) in name order.
        h.clock.advance(10)
        try await h.env.save(b, secret: nil, in: ctx.session)
        await list.load()
        let settings = SettingsModel(ctx: ctx)
        await settings.update { $0.listSort = .updatedAt }
        #expect(list.others.map(\.title) == ["Bravo", "Alpha"])
        #expect(list.favorites.map(\.title) == ["Alpha", "Bravo"])

        // Lock and unlock: global sort preference must be remembered.
        await h.app.lock()
        await h.app.unlock(password: "password123")
        let reopened = try #require(h.app.context)
        let list2 = LoginListModel(ctx: reopened)
        await list2.load()
        #expect(reopened.settings.listSort == .updatedAt)
        #expect(list2.others.map(\.title) == ["Bravo", "Alpha"])
        #expect(list2.favorites.map(\.title) == ["Alpha", "Bravo"])
    }

    @Test func navigationMemoryPreservedAcrossLockAndClearedOnRestore() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let itemID = ItemID()
        ctx.navigation.selectedTab = .logins
        ctx.navigation.loginsPath = [.detail(itemID)]
        ctx.navigation.setNotesPath([.editor(nil), .editor(itemID)])
        ctx.navigation.setSettingsPath([.backup, .recoveryKit, .changePassword])
        #expect(ctx.navigation.notesPath == [.editor(itemID)])
        #expect(ctx.navigation.settingsPath == [.backup])

        await h.app.lock(reason: .background)
        #expect(h.app.context == nil)
        await h.app.unlock(password: "password123")
        #expect(h.app.context?.navigation.selectedTab == .logins)
        #expect(h.app.context?.navigation.loginsPath == [.detail(itemID)])

        await h.app.didRestoreVault()
        #expect(h.app.navigation.selectedTab == .logins)
        #expect(h.app.navigation.loginsPath.isEmpty)
        #expect(h.app.navigation.notesPath.isEmpty)
        #expect(h.app.navigation.settingsPath.isEmpty)
    }

    /// Typing goes through the debounce; the search must still complete. Previously `run()` cancelled
    /// its own debounce task, so the database read failed and every search came back empty.
    @Test func debouncedTypingFindsResults() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let a = try await h.addLogin("GitHub", in: ctx)
        let search = GlobalSearchModel(ctx: ctx, debounce: .milliseconds(10))
        for prefix in ["g", "gi", "git", "gith"] { search.query = prefix }
        for _ in 0..<100 where search.results.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        #expect(search.results.map(\.id) == [a.id])
    }

    @Test func loginWithTwoFactorCreatesTOTPShownOnCodesTab() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let edit = LoginEditModel(id: nil, ctx: ctx)
        await edit.load()
        edit.title = "GitHub"; edit.username = "octocat"
        edit.twoFactor.secret = "JBSWY3DPEHPK3PXP"
        #expect(edit.hasTwoFactor)
        #expect(await edit.save())

        let list = LoginListModel(ctx: ctx)
        await list.load()
        #expect(list.rows[0].hasLinkedTOTP)
        let d = LoginDetailModel(id: list.rows[0].id, ctx: ctx)
        await d.load()
        #expect(d.code(at: Date())?.current.count == 6)

        let otp = OTPListModel(ctx: ctx)
        await otp.load()
        let row = try #require(otp.rows.first)
        #expect(otp.rows.count == 1)
        #expect(row.entry.issuer == "GitHub")      // defaults from the login
        #expect(row.entry.account == "octocat")
        #expect(row.entry.linkedLogin == list.rows[0].id)
    }

    @Test func editingLoginUpdatesSameTOTPAndRemovalTrashesIt() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let create = LoginEditModel(id: nil, ctx: ctx)
        await create.load()
        create.title = "Site"
        create.twoFactor.accept(scanned: "otpauth://totp/ACME:bob?secret=JBSWY3DPEHPK3PXP&issuer=ACME&digits=8")
        #expect(await create.save())
        let loginID = try #require(await h.env.list(ItemQuery.live.kinds([.login]), in: ctx.session).first?.id)

        let reedit = LoginEditModel(id: loginID, ctx: ctx)
        await reedit.load()
        #expect(reedit.hasTwoFactor)
        #expect(!reedit.hasChanges)
        #expect(reedit.twoFactor.digits == 8)
        reedit.twoFactor.period = 60
        #expect(await reedit.save())
        let otps = try await h.env.list(ItemQuery.live.kinds([.totp]), in: ctx.session)
        #expect(otps.count == 1)                    // updated in place, not duplicated
        guard case .totp(let e)? = otps.first?.payload else { Issue.record("no totp"); return }
        #expect(e.period == 60 && e.issuer == "ACME")

        let remove = LoginEditModel(id: loginID, ctx: ctx)
        await remove.load()
        remove.removeTwoFactor()
        #expect(await remove.save())
        #expect(try await h.env.list(ItemQuery.live.kinds([.totp]), in: ctx.session).isEmpty)
        #expect(try await h.env.list(ItemQuery.trash.kinds([.totp]), in: ctx.session).count == 1)
        let list = LoginListModel(ctx: ctx)
        await list.load()
        #expect(!list.rows[0].hasLinkedTOTP)
    }

    @Test func invalidTwoFactorBlocksSave() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let edit = LoginEditModel(id: nil, ctx: ctx)
        await edit.load()
        edit.title = "X"
        edit.twoFactor.secret = "not base32!"
        #expect(!(await edit.save()))
        #expect(edit.errorMessage == "密钥不是有效的 Base32")
        #expect(try await h.env.list(ItemQuery.live, in: ctx.session).isEmpty)
    }
}

@MainActor
@Suite struct OTPModelTests {
    @Test func uriAndManualParsing() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let m = OTPAddModel(ctx: ctx)
        m.secret = "not base32!"; m.issuer = "x"
        #expect(await m.save() == 0)
        #expect(m.errorMessage == "密钥不是有效的 Base32")
        m.accept(scanned: "otpauth://totp/ACME:bob?secret=JBSWY3DPEHPK3PXP&issuer=ACME")
        #expect(m.mode == .uri)
        #expect(await m.save() == 1)
        let list = OTPListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.first?.entry.issuer == "ACME")
    }

    @Test func copiesNextCodeInLastThreeSeconds() {
        let row = OTPRow(id: ItemID(), item: Item(createdAt: Date(), payload: .totp(TOTPEntry(issuer: "a", account: ""))),
                         entry: TOTPEntry(issuer: "a", account: ""), seed: Data("12345678901234567890".utf8))
        let late = Date(timeIntervalSince1970: 59)   // 1 s left
        let early = Date(timeIntervalSince1970: 31)
        #expect(row.codeToCopy(at: late) == row.window(at: late).next)
        #expect(row.codeToCopy(at: early) == row.window(at: early).current)
        #expect(row.window(at: late).isUrgent)
        #expect(OTPFormatting.group("123456") == "123 456")
    }

    @Test func editingKeepsIDLinkAndUpdatesSeed() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let login = try await h.addLogin("Owner", in: ctx)
        let add = OTPAddModel(ctx: ctx)
        add.issuer = "Old"; add.secret = "JBSWY3DPEHPK3PXP"
        #expect(await add.save() == 1)
        let tid = try #require(await h.env.list(ItemQuery.live.kinds([.totp]), in: ctx.session).first?.id)
        try await h.env.link(login: login.id, totp: tid, in: ctx.session)

        let edit = OTPAddModel(ctx: ctx, editing: tid)
        await edit.load()
        #expect(edit.isEditing && edit.issuer == "Old" && edit.secret == "JBSWY3DPEHPK3PXP")
        edit.issuer = "New"; edit.secret = "GEZDGNBVGY3TQOJQ"
        #expect(await edit.save() == 1)

        let list = OTPListModel(ctx: ctx)
        await list.load()
        let row = try #require(list.rows.first)
        #expect(list.rows.count == 1 && row.id == tid)
        #expect(row.entry.issuer == "New")
        #expect(row.entry.linkedLogin == login.id)
        #expect(row.seed == Data("12345678901234567890".utf8.prefix(10)))
    }

    @Test func favoritesAndPersistedSortOrder() async throws {
        let h = Harness()
        let ctx = await h.unlocked()

        let add1 = OTPAddModel(ctx: ctx)
        add1.issuer = "Zeta"; add1.secret = "JBSWY3DPEHPK3PXP"; add1.favorite = true
        #expect(await add1.save() == 1)
        h.clock.advance(10)
        let add2 = OTPAddModel(ctx: ctx)
        add2.issuer = "Alpha"; add2.secret = "GEZDGNBVGY3TQOJQ"
        #expect(await add2.save() == 1)

        let list = OTPListModel(ctx: ctx)
        await list.load()
        #expect(ctx.settings.listSort == .name)
        #expect(list.others.map(\.entry.issuer) == ["Alpha", "Zeta"])
        #expect(list.favorites.map(\.entry.issuer) == ["Zeta"])

        // Toggle favorite on Alpha via list model.
        let alpha = try #require(list.others.first { $0.entry.issuer == "Alpha" })
        h.clock.advance(10)
        await list.toggleFavorite(alpha)
        #expect(list.favorites.map(\.entry.issuer) == ["Alpha", "Zeta"])

        // Switch global sort order in Settings to updatedAt:
        // "全部" (others) reflects modified time (Alpha newest), while "收藏" stays in name order.
        let settings = SettingsModel(ctx: ctx)
        await settings.update { $0.listSort = .updatedAt }
        #expect(list.others.map(\.entry.issuer) == ["Alpha", "Zeta"])
        #expect(list.favorites.map(\.entry.issuer) == ["Alpha", "Zeta"])

        // Update Zeta's issuer via edit while keeping it favorited -> Zeta becomes newest in "全部",
        // while "收藏" stays unaffected in alphabetical order.
        let zeta = try #require(list.others.first { $0.entry.issuer == "Zeta" })
        h.clock.advance(10)
        let editZeta = OTPAddModel(ctx: ctx, editing: zeta.id)
        await editZeta.load()
        editZeta.issuer = "Zeta2"
        #expect(await editZeta.save() == 1)
        await list.load()
        #expect(list.others.map(\.entry.issuer) == ["Zeta2", "Alpha"])
        #expect(list.favorites.map(\.entry.issuer) == ["Alpha", "Zeta2"])

        // Unfavorite Zeta2 via detail model.
        h.clock.advance(10)
        let detail = OTPDetailModel(id: zeta.id, ctx: ctx)
        await detail.load()
        await detail.toggleFavorite()
        await list.load()
        #expect(list.favorites.map(\.entry.issuer) == ["Alpha"])
        #expect(list.others.map(\.entry.issuer) == ["Zeta2", "Alpha"])

        // Lock and unlock: global sort order and favorites must both persist.
        await h.app.lock()
        await h.app.unlock(password: "password123")
        let reopened = try #require(h.app.context)
        let list2 = OTPListModel(ctx: reopened)
        await list2.load()
        #expect(reopened.settings.listSort == .updatedAt)
        #expect(list2.others.map(\.entry.issuer) == ["Zeta2", "Alpha"])
        #expect(list2.favorites.map(\.entry.issuer) == ["Alpha"])
    }

    @Test func livePreviewWorksBeforeSaveAndRecordsCreatedID() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let add = OTPAddModel(ctx: ctx)

        // Incomplete / invalid secret yields empty preview without setting an error.
        add.secret = "ABC"
        #expect(add.previewEntries.isEmpty)
        #expect(add.errorMessage == nil)

        // Valid Base32 secret immediately produces a live preview that can be copied.
        add.issuer = "GitHub"
        add.secret = "JBSWY3DPEHPK3PXP"
        let manualPreview = try #require(add.previewEntries.first)
        #expect(manualPreview.entry.issuer == "GitHub")
        let t = Date(timeIntervalSince1970: 31)
        add.copyPreview(manualPreview, at: t)
        let expectedCode = TOTPGenerator.window(for: manualPreview.entry, seed: manualPreview.seed, at: t).current
        #expect(h.clipboard.copied.last?.0 == expectedCode)

        // Scanning an otpauth:// URI switches to URI mode and updates the live preview immediately.
        add.accept(scanned: "otpauth://totp/Cloudflare:ops@example.com?secret=GEZDGNBVGY3TQOJQ&issuer=Cloudflare")
        let uriPreview = try #require(add.previewEntries.first)
        #expect(uriPreview.entry.issuer == "Cloudflare")
        #expect(uriPreview.entry.account == "ops@example.com")

        #expect(await add.save() == 1)
        let savedID = try #require(add.savedIDs.first)
        let list = OTPListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.map(\.id) == [savedID])
    }
}

@MainActor
@Suite struct NoteModelTests {
    @Test func autosaveAndDiscardEmpty() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let editor = NoteEditorModel(id: nil, ctx: ctx, debounce: .milliseconds(20))
        await editor.load()
        editor.text = "Title\nbody"
        try await Task.sleep(for: .milliseconds(200))
        #expect(editor.saveCount == 1)
        let list = NoteListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.map(\.title) == ["Title"])

        editor.text = "   "
        await editor.close()
        await list.load()
        #expect(list.rows.isEmpty)
        let trash = TrashModel(ctx: ctx)
        await trash.load()
        #expect(trash.rows.isEmpty)
    }

    /// Typing during a save used to cancel the in-flight SQLite write and show "存储错误（-1）".
    @Test func typingDuringSaveNeverCancelsWrite() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let editor = NoteEditorModel(id: nil, ctx: ctx, debounce: .milliseconds(1))
        await editor.load()
        for i in 0..<30 {
            editor.text = "Title \(i)\nbody"
            try await Task.sleep(for: .milliseconds(1))
        }
        try await Task.sleep(for: .milliseconds(100))
        await editor.close()
        #expect(h.app.hud.current?.isError != true)
        let list = NoteListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.map(\.title) == ["Title 29"])
    }

    @Test func pinnedFirst() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        for (t, p) in [("a", false), ("b", true)] {
            try await h.env.save(Item(createdAt: h.clock.now, payload: .note(Note(title: t, pinned: p))),
                                 secret: .note(NoteSecret(body: t)), in: ctx.session)
        }
        let list = NoteListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.first?.title == "b")
    }
}

@MainActor
@Suite struct WalletModelTests {
    @Test func createSkipMarksUnbacked() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let c = WalletCreateModel(ctx: ctx)
        c.chains = [.eth]
        await c.create()
        #expect(c.step == .words)
        #expect(c.words.count == 12)
        c.skip()
        let list = WalletListModel(ctx: ctx)
        await list.load()
        #expect(list.unbackedCount == 1)
    }

    @Test func quizMarksBackedUp() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let c = WalletCreateModel(ctx: ctx)
        await c.create()
        c.startQuiz(indices: [0, 5, 11])
        c.answers = [0: "wrong"]
        await c.verifyQuiz()
        #expect(c.quizFailed)
        let words = c.words
        c.answers = [0: words[0], 5: words[5].uppercased(), 11: words[11]]
        await c.verifyQuiz()
        #expect(c.step == .done)
        let list = WalletListModel(ctx: ctx)
        await list.load()
        #expect(list.unbackedCount == 0)
    }

    @Test func mnemonicImportValidation() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let m = MnemonicImportModel(ctx: ctx)
        #expect(m.status.text == "已输入 0/12")
        m.edit("ab", at: 0)
        #expect(m.suggestions(for: 0) == ["abandon", "ability", "able", "about", "above", "absent"])
        m.edit("abse ", at: 0)
        #expect(m.words[0] == "absent")
        #expect(m.focusedIndex == 1)
        m.edit("qq", at: 1)
        #expect(m.isInvalid(1))
        m.paste(Array(repeating: "able", count: 11).joined(separator: " ") + " zoo")
        #expect(m.status == (false, "助记词校验和不正确"))
        m.paste(Array(repeating: "able", count: 12).joined(separator: "\n"))
        #expect(m.status.ok)
        #expect(await m.save())
    }

    @Test func detailAddAccountRenameHide() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let c = WalletCreateModel(ctx: ctx)
        c.chains = [.eth, .btc]
        await c.create()
        let id = try #require(c.walletID)
        let d = WalletDetailModel(id: id, ctx: ctx)
        await d.load()
        #expect(d.groups.map(\.chain) == [.eth, .btc])
        #expect(d.nextPath(for: .eth) == "m/44'/60'/0'/0/1")
        await d.addAccount(.eth)
        #expect(d.groups[0].accounts.count == 2)
        let acc = d.groups[0].accounts[1]
        await d.rename("Main", account: acc.id)
        #expect(d.account(acc.id)?.name == "Main")
        await d.setHidden(acc.id, true)
        #expect(d.groups[0].accounts.count == 1)
        d.showHidden = true
        #expect(d.groups[0].accounts.count == 2)
        await d.revealMnemonic()
        #expect(d.revealedWords?.count == 12)
        await d.exportKey(acc)
        #expect(d.revealedKey == "0xkey1")
    }

    @Test func watchAddressValidation() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let m = SingleKeyImportModel(ctx: ctx, watchOnly: true)
        m.text = "0x123"
        #expect(!m.isValid)
        m.text = "0x" + String(repeating: "a", count: 40)
        #expect(m.isValid)
        #expect(await m.save())
        #expect(AddressFormatting.parts("0x1234567890abcdef").head == "0x1234")
        #expect(AddressFormatting.parts("0x1234567890abcdef").tail == "abcdef")
    }

    @Test func detailCanMarkBackedUpDirectly() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let c = WalletCreateModel(ctx: ctx)
        c.chains = [.eth]
        await c.create()
        let id = try #require(c.walletID)
        c.skip()

        let list = WalletListModel(ctx: ctx)
        await list.load()
        #expect(list.unbackedCount == 1)
        #expect(list.firstUnbackedID == id)

        let d = WalletDetailModel(id: id, ctx: ctx)
        await d.load()
        #expect(d.wallet?.backedUp == false)
        #expect(await d.markBackedUp())
        #expect(d.wallet?.backedUp == true)

        await list.load()
        #expect(list.unbackedCount == 0)
        #expect(list.firstUnbackedID == nil)
    }

    @Test func detailBackupQuizMarksBackedUp() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let c = WalletCreateModel(ctx: ctx)
        c.chains = [.eth]
        await c.create()
        let id = try #require(c.walletID)
        c.skip()

        let d = WalletDetailModel(id: id, ctx: ctx)
        await d.load()
        await d.revealMnemonic()
        let words = try #require(d.revealedWords)
        d.startBackupQuiz(indices: [0, 5, 11])
        d.answers = [0: "wrong", 5: words[5], 11: words[11]]
        #expect(!(await d.verifyBackupQuiz()))
        #expect(d.quizFailed)
        #expect(d.wallet?.backedUp == false)

        d.answers = [0: words[0], 5: words[5].uppercased(), 11: " \(words[11]) "]
        #expect(await d.verifyBackupQuiz())
        #expect(!d.quizFailed)
        #expect(d.wallet?.backedUp == true)
        #expect(d.revealedWords == nil && d.quizIndices.isEmpty)
    }
}

@MainActor
@Suite struct SettingsModelTests {
    @Test func archiveGroupsAndCascade() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let add = OTPAddModel(ctx: ctx)
        add.issuer = "G"; add.secret = "JBSWY3DPEHPK3PXP"
        _ = await add.save()
        let otp = OTPListModel(ctx: ctx); await otp.load()
        let login = try await h.addLogin("L", in: ctx)
        try await h.env.link(login: login.id, totp: otp.rows[0].id, in: ctx.session)

        await LoginListModel(ctx: ctx).archive(login.id, cascade: .includeLinkedTOTP)
        let archive = ArchiveModel(ctx: ctx)
        await archive.load()
        #expect(archive.groups.map(\.kind) == [.login, .totp])
        #expect(archive.groups[0].rows[0].hasLinkedTOTP)
        await archive.unarchive(login.id, cascade: .itemOnly)
        #expect(archive.groups.map(\.kind) == [.totp])
    }

    @Test func backupWarnsBeforeFirstNetworkAccessAndConfirmsOverwrite() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        h.backup.remote = RemoteState(exists: true, bytes: 10)
        let m = BackupModel(ctx: ctx)
        await m.load()
        m.choice = .webdav
        m.serverURL = "ftp://dav.example.com"
        await m.apply()
        #expect(h.app.hud.current?.text == "只允许 HTTP 或 HTTPS 地址")
        #expect(m.networkWarning == nil && h.backup.probes == 0)

        // Valid HTTP while offline: accepted and warns before any network call; cancel triggers zero network calls.
        m.serverURL = "http://dav.example.com:5005"
        await m.testConnection()
        #expect(m.networkWarning != nil && h.backup.webdavTests == 0)
        m.cancelNetworkAccess()
        #expect(m.networkWarning == nil && h.backup.webdavTests == 0)

        m.serverURL = "https://dav.example.com"
        await m.apply()
        #expect(m.networkWarning != nil && h.backup.probes == 0)
        #expect(m.overwriteAsk == nil && h.backup.config.target == nil)

        // User consents to network access — simulate SwiftUI alert dismissing (clearing `networkWarning`)
        // BEFORE the button's async task runs with the `presenting:` captured action.
        let capturedAction = try #require(m.networkWarning)
        m.cancelNetworkAccess()
        await m.confirmNetworkAccess(capturedAction)
        #expect(h.backup.probes == 1)
        #expect(m.overwriteAsk != nil)
        #expect(h.backup.config.target == nil)
        // Simulate confirmationDialog clearing `overwriteAsk` before the button action runs.
        let capturedTarget = try #require(m.overwriteAsk)
        m.overwriteAsk = nil
        m.confirmOverwrite(capturedTarget)
        #expect(h.backup.config.target?.kind == .webdav)
        #expect(m.config.target?.kind == .webdav)

        // Once backup is already enabled, testing connection does not re-warn.
        await m.testConnection()
        #expect(m.networkWarning == nil && h.backup.webdavTests == 1)
    }

    @Test func icloudApplySavesConfigAfterAlertDismissalRace() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        h.backup.remote = RemoteState(exists: false, bytes: nil)
        let m = BackupModel(ctx: ctx)
        await m.load()
        m.choice = .icloud
        await m.apply()
        let action = try #require(m.networkWarning)
        // SwiftUI clears `isPresented` before running the button's Task.
        m.cancelNetworkAccess()
        await m.confirmNetworkAccess(action)
        #expect(h.backup.probes == 1)
        #expect(h.backup.config.target?.kind == .icloud)
        #expect(m.config.target?.kind == .icloud)
    }

    @Test func iCloudRestoreScanSelectAndNetworkGate() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let imp = ImportDataModel(ctx: ctx)
        // Offline by default: requesting iCloud restore shows network warning first.
        imp.requestICloudRestore()
        #expect(imp.showICloudNetworkWarning && !imp.showICloudRestore)
        imp.confirmICloudNetworkAccess()
        #expect(!imp.showICloudNetworkWarning && imp.showICloudRestore)

        // When backup target is already configured, skips network warning.
        h.backup.config.target = .icloud(ICloudConfig())
        let imp2 = ImportDataModel(ctx: ctx)
        imp2.requestICloudRestore()
        #expect(!imp2.showICloudNetworkWarning && imp2.showICloudRestore)

        // ICloudRestoreModel scans, auto-selects first backup, handles errors, then restores.
        let file = ICloudBackupFile(displayPath: "MasterPass/vault.mpdb", url: URL(fileURLWithPath: "/tmp/vault.mpdb"),
                                    bytes: 4096, isDownloaded: false)
        h.restore.iCloudBackups = [file]
        var restored = false
        let rm = ICloudRestoreModel(service: h.restore, replacesExistingVault: true) { restored = true }
        await rm.scan()
        #expect(h.restore.listCalls == 1)
        #expect(rm.selected == file)
        #expect(!rm.canRestore)
        rm.password = "pw123456"; rm.secretKey = "SK-123"
        #expect(rm.canRestore)

        h.restore.restoreError = VaultError.wrongCredential
        #expect(!(await rm.restore()))
        #expect(rm.restoreError == "密码不正确" && !restored)

        h.restore.restoreError = nil
        #expect(await rm.restore())
        #expect(restored && h.restore.restoredICloud == [file])
        #expect(rm.password.isEmpty && rm.secretKey.isEmpty)
    }

    @Test func onboardingDidRestoreMovesToLockScreen() async {
        let h = Harness(faceID: true)
        await h.app.start()
        #expect(h.app.phase == .onboarding)
        await h.app.didRestoreVault()
        #expect(h.app.phase == .locked)
        #expect(!h.app.autoBiometricsAllowed)
    }

    @Test func newVaultUsesTimestampedBackupNameAndClearsStaleTarget() async throws {
        let h = Harness()
        // Simulate leftover Keychain backup config from a previous install/vault.
        h.backup.config.target = .icloud(ICloudConfig(fileName: "MasterPass/vault.mpdb"))
        let ctx = await h.unlocked()
        // Creating a new vault must clear stale target so it cannot overwrite earlier backups.
        #expect(h.backup.config.target == nil)

        let expected = BackupFileNaming.fileName(for: h.clock.now)
        #expect(expected == "vault-\(Int64(h.clock.now.timeIntervalSince1970)).mpdb")
        #expect(BackupFileNaming.fileName(for: Date(timeIntervalSince1970: 1_764_249_401)) == "vault-1764249401.mpdb")

        let m = BackupModel(ctx: ctx)
        await m.load()
        #expect(m.fileName == "MasterPass/\(expected)")
        #expect(m.filePath == "/MasterPass/\(expected)")
        #expect(m.fileName != "MasterPass/vault.mpdb")
    }

    @Test func settingsPersistAndChangePassword() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let s = SettingsModel(ctx: ctx)
        await s.update { $0.clipboardClear = .never }
        #expect(try! await h.env.loadSettings(in: ctx.session).clipboardClear == .never)
        let cp = ChangePasswordModel(ctx: ctx)
        cp.old = "wrong"; cp.new = "newpassword"; cp.confirm = "newpassword"
        #expect(!(await cp.submit()))
        #expect(cp.errorMessage == "密码不正确")
        cp.old = "password123"
        #expect(await cp.submit())
        await h.app.lock()
        await h.app.unlock(password: "newpassword")
        #expect(h.app.phase == .unlocked)
    }

    @Test func menuVisibilityEnforcesMinimumThreeIncludingSettingsAndPersists() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let s = SettingsModel(ctx: ctx)

        // Default: all 4 feature tabs + Settings = 5 visible menus.
        #expect(s.visibleTabCount == 5)
        #expect(ctx.isTabEnabled(.settings))
        #expect(AppSettings.normalizedEnabledTabs([]).count == AppSettings.minimumFeatureTabs)
        #expect(AppSettings.normalizedEnabledTabs([.notes]).count == AppSettings.minimumFeatureTabs)

        // Can disable 2 feature tabs (leaving logins, otp, settings = 3 menus).
        #expect(await s.setTab(.wallets, enabled: false))
        #expect(s.visibleTabCount == 4)
        #expect(await s.setTab(.notes, enabled: false))
        #expect(s.visibleTabCount == 3)
        #expect(!s.canDisable(.logins))
        #expect(!s.canDisable(.otp))

        // Refuses disabling a 3rd feature tab (would drop below 3 total menus).
        #expect(!(await s.setTab(.otp, enabled: false)))
        #expect(s.visibleTabCount == 3)
        #expect(ctx.isTabEnabled(.logins) && ctx.isTabEnabled(.otp) && ctx.isTabEnabled(.settings))

        // Selected tab falls back automatically if disabled.
        #expect(await s.setTab(.notes, enabled: true))
        ctx.navigation.selectedTab = .notes
        #expect(await s.setTab(.notes, enabled: false))
        #expect(ctx.navigation.selectedTab == .logins)

        // Persists across lock/unlock.
        await h.app.lock()
        await h.app.unlock(password: "password123")
        let unlockedCtx = try #require(h.app.context)
        #expect(unlockedCtx.settings.enabledTabs == [.logins, .otp])
        #expect(unlockedCtx.settings.totalVisibleTabCount == 3)
        #expect(unlockedCtx.isTabEnabled(.settings))
    }

    @Test func wipeRequiresWord() async {
        let h = Harness()
        let ctx = await h.unlocked()
        let s = SettingsModel(ctx: ctx)
        await s.wipe(confirmation: "删除")
        #expect(h.app.phase == .unlocked)
    }

    @Test func revealSecretKeyAndExportRequireMasterPassword() async {
        let h = Harness()
        let ctx = await h.unlocked()

        let rk = RecoveryKitModel(ctx: ctx)
        #expect(!(await rk.reveal(password: "wrong")))
        #expect(rk.secretKey == nil)
        #expect(await rk.reveal(password: "password123"))
        #expect(rk.secretKey == "SK")

        let s = SettingsModel(ctx: ctx)
        #expect(!(await s.exportDatabase(password: "wrong")))
        #expect(s.exportURL == nil)
        #expect(await s.exportDatabase(password: "password123"))
        let url = s.exportURL
        #expect(url != nil)
        s.clearExport()
        #expect(s.exportURL == nil)
        #expect(h.exporter.cleaned == [url!])
    }

    @Test func unlockWithRecoveryCode() async {
        let h = Harness()
        _ = await h.unlocked()
        let code = h.app.pendingKit!.recoveryCode
        await h.app.lock()
        #expect(h.app.phase == .locked)
        #expect(!(await h.app.unlock(recoveryCode: "001122")))
        #expect(h.app.phase == .locked)
        #expect(await h.app.unlock(recoveryCode: code))
        #expect(h.app.phase == .unlocked)
    }
}

@MainActor
@Suite struct RouterAndErrorTests {
    @Test func routerPushPopSheet() {
        let r = Router<LoginRoute, LoginSheet>()
        let id = ItemID()
        r.push(.detail(id)); r.push(.history(id))
        #expect(r.path == [.detail(id), .history(id)])
        r.pop()
        #expect(r.path == [.detail(id)])
        r.popToRoot()
        #expect(r.path.isEmpty)
        r.present(.edit(nil))
        #expect(r.sheet == .edit(nil))
        r.dismissSheet()
        #expect(r.sheet == nil)
    }

    @Test func routerSplitViewPrimaryAndDetailPathsStayInSync() {
        let r = Router<LoginRoute, LoginSheet>()
        let first = ItemID()
        let second = ItemID()

        #expect(r.primaryRoute == nil && r.detailPath.isEmpty)

        // Selecting a primary route populates path; nested pushes extend detailPath.
        r.primaryRoute = .detail(first)
        #expect(r.path == [.detail(first)])
        #expect(r.primaryRoute == .detail(first) && r.detailPath.isEmpty)

        r.detailPath = [.history(first)]
        #expect(r.path == [.detail(first), .history(first)])
        #expect(r.primaryRoute == .detail(first))
        #expect(r.detailPath == [.history(first)])

        // Re-selecting the same primary route preserves nested detailPath (e.g. fold/unfold).
        r.primaryRoute = .detail(first)
        #expect(r.path == [.detail(first), .history(first)])

        // Switching primary selection clears nested sub-routes from the previous item.
        r.primaryRoute = .detail(second)
        #expect(r.path == [.detail(second)])
        #expect(r.detailPath.isEmpty)

        // Clearing primary selection pops everything cleanly.
        r.primaryRoute = nil
        #expect(r.path.isEmpty && r.detailPath.isEmpty)
    }

    @Test func errorMessages() {
        #expect(ErrorPresenter.message(for: VaultError.wrongCredential) == "密码不正确")
        #expect(ErrorPresenter.message(for: BackupError.http(status: 507)) == "服务器返回错误（HTTP 507）")
        #expect(ErrorPresenter.message(for: WalletError.unknownWord(index: 2)) == "第 3 个单词不在词表中")
        #expect(ErrorPresenter.message(for: WalletUseCaseError.wallet(.badChecksum)) == "助记词校验和不正确")
        #expect(ErrorPresenter.message(for: UnlockError.throttled(until: Date().addingTimeInterval(30))).contains("秒后再试"))
    }

    @Test func buildProvenanceURLsAndFallbacks() {
        let dev = BuildProvenance(version: "1.2.3", build: "7", commitHash: "dev", gitTag: "",
                                  repositoryURLString: "https://github.com/acme/masterpass")
        #expect(dev.displayTag == "v1.2.3")
        #expect(dev.tagURL?.absoluteString == "https://github.com/acme/masterpass/releases/tag/v1.2.3")
        #expect(dev.repositoryURL?.absoluteString == "https://github.com/acme/masterpass")
        #expect(dev.commitURL == nil)

        let tagged = BuildProvenance(version: "1.2.3", build: "7", commitHash: "a1b2c3d4e5f6", gitTag: "v1.2.3",
                                     repositoryURLString: "https://github.com/acme/masterpass")
        #expect(tagged.displayTag == "v1.2.3")
        #expect(tagged.commitURL?.absoluteString == "https://github.com/acme/masterpass/commit/a1b2c3d4e5f6")

        #expect(BuildProvenance.privacyPolicyURL(for: ["en"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=en")
        #expect(BuildProvenance.privacyPolicyURL(for: ["zh-Hans"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=zh-Hans")
        #expect(BuildProvenance.privacyPolicyURL(for: ["zh-Hant-TW"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=zh-Hant")
        #expect(BuildProvenance.privacyPolicyURL(for: ["ja"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=ja")
        #expect(BuildProvenance.privacyPolicyURL(for: ["ko"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=ko")
        #expect(BuildProvenance.privacyPolicyURL(for: ["fr"])?.absoluteString == "https://masterpass.zifx.net/privacy.html?lang=en")
    }
}

@MainActor
@Suite struct OCRBufferTests {
    @Test func parseLinesNormalizesLineEndingsAndDropsBlankLines() {
        let raw = "  user@example.com  \r\n\n   \r  P@ssw0rd! \n\t\nRECOVERY-0123  "
        #expect(OCRBuffer.parseLines(from: raw) == ["user@example.com", "P@ssw0rd!", "RECOVERY-0123"])
        #expect(OCRBuffer.countNonEmptyLines(in: raw) == 3)
        #expect(OCRBuffer.parseLines(from: "   \n\r\n\t  ").isEmpty)
        #expect(OCRBuffer.countNonEmptyLines(in: "   \n\r\n\t  ") == 0)
        #expect(OCRBuffer.countNonEmptyLines(in: "") == 0)
        #expect(OCRBuffer.countNonEmptyLines(in: "single") == 1)
        #expect(OCRBuffer.countNonEmptyLines(in: "a\r\nb\rc\n") == 3)
    }

    @Test func replaceAppendRemoveAndClearManageExpansionState() {
        let buffer = OCRBuffer()
        #expect(buffer.isEmpty)

        buffer.replace(with: "line1\nline2")
        #expect(buffer.count == 2)
        #expect(buffer.joinedText == "line1\nline2")
        buffer.isExpanded = true

        buffer.append("\nline3\n")
        #expect(buffer.lines.map(\.text) == ["line1", "line2", "line3"])
        #expect(buffer.isExpanded)

        buffer.remove(id: buffer.lines[1].id)
        #expect(buffer.lines.map(\.text) == ["line1", "line3"])

        buffer.remove(id: buffer.lines[0].id)
        buffer.remove(id: buffer.lines[0].id)
        #expect(buffer.isEmpty)
        #expect(!buffer.isExpanded)

        buffer.replace(with: "secret")
        buffer.isExpanded = true
        buffer.isPresentingCapture = true
        buffer.clear()
        #expect(buffer.isEmpty)
        #expect(!buffer.isExpanded)
        #expect(!buffer.isPresentingCapture)
    }

    @Test func copyFromOCRBufferEnforcesExpirationEvenWhenClipboardClearIsNever() async {
        let h = Harness()
        let ctx = await h.unlocked()
        ctx.copyFromOCRBuffer("line-a")
        #expect(h.clipboard.copied.last?.0 == "line-a")
        #expect(h.clipboard.copied.last?.1 == 60)
        #expect(h.app.hud.current?.text == "已拷贝 OCR 内容，60 秒后清除")

        await ctx.updateSettings { $0.clipboardClear = .never }
        ctx.copyFromOCRBuffer("line-b")
        #expect(h.clipboard.copied.last?.0 == "line-b")
        #expect(h.clipboard.copied.last?.1 == VaultContext.maxOCRClipboardSeconds)
        #expect(h.app.hud.current?.text == "已拷贝 OCR 内容，\(VaultContext.maxOCRClipboardSeconds) 秒后清除")
    }

    @Test func vaultLockClearsOCRBuffer() async {
        let h = Harness()
        let ctx = await h.unlocked()
        ctx.ocrBuffer.replace(with: "alpha\nbeta")
        ctx.ocrBuffer.isExpanded = true
        ctx.ocrBuffer.isPresentingCapture = true

        await h.app.lock()
        #expect(ctx.ocrBuffer.isEmpty)
        #expect(!ctx.ocrBuffer.isExpanded)
        #expect(!ctx.ocrBuffer.isPresentingCapture)
        #expect(h.app.context == nil)
    }

    @Test func applyOCRBufferLineInsertsWhenFocusedAndFallsBackToCopyOtherwise() async {
        @MainActor final class FocusProbe {
            var hasFocus = true
            var inserted: [String] = []
        }
        let h = Harness()
        let probe = FocusProbe()
        h.app.insertIntoActiveInput = { text in
            guard probe.hasFocus else { return false }
            probe.inserted.append(text)
            return true
        }
        let ctx = await h.unlocked()

        // Active input focused: inserts directly without touching system clipboard.
        #expect(ctx.applyOCRBufferLine("alice@example.com") == true)
        #expect(probe.inserted == ["alice@example.com"])
        #expect(h.clipboard.copied.isEmpty)
        #expect(h.app.hud.current?.text == "已填入输入框")

        // No input focused: falls back to expiring clipboard copy.
        probe.hasFocus = false
        #expect(ctx.applyOCRBufferLine("S3cret!") == false)
        #expect(probe.inserted == ["alice@example.com"])
        #expect(h.clipboard.copied.last?.0 == "S3cret!")
        #expect(h.clipboard.copied.last?.1 == 60)
        #expect(h.app.hud.current?.text == "已拷贝 OCR 内容，60 秒后清除")
    }

    @Test func saveOCRNotePersistsNoteAndBumpsRevision() async throws {
        let h = Harness()
        let ctx = await h.unlocked()
        let list = NoteListModel(ctx: ctx)
        await list.load()
        #expect(list.rows.isEmpty)
        #expect(ctx.notesRevision == 0)

        // Blank text does not create a note or bump revision.
        #expect(await ctx.saveOCRNote("   \n\t  ") == false)
        #expect(ctx.notesRevision == 0)

        #expect(await ctx.saveOCRNote("  Recovery Backup\nLine 2  ") == true)
        #expect(ctx.notesRevision == 1)
        #expect(h.app.hud.current?.text == "已存为新笔记")

        await list.load()
        #expect(list.rows.count == 1)
        #expect(list.rows.first?.title == "Recovery Backup")
    }
}
