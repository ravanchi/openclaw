# OpenClaw for iPhone

> **Setup** — This fork uses OpenClaw’s standard [Gateway setup](https://github.com/openclaw/openclaw#install) and [iOS build instructions](https://github.com/openclaw/openclaw/blob/main/apps/ios/README.md#exact-xcode-manual-deploy-flow). To try the prototype, run the iOS build steps from this fork.

## What I prioritized for the four-hour challenge

I started with four moments at home when my computer might be a few steps away, but sitting down at it isn’t practical.

- **Holding or feeding my baby.** With one hand free, I want to press the Action Button and dictate a task to my agent.
- **Cooking.** With both hands busy, I want to ask a question, hear the answer, and ask a follow-up without touching my phone.
- **Winding down in bed.** Before I go to sleep, I want to glance at Home and see what finished, what needs me, and what’s scheduled for tomorrow.
- **Lounging and new idea/thought comes in**: I want to have my agent readily available for me to talk with and delegate

Those moments shaped where I spent my time and I wanted to explore what a mobile-first relationship with personal AI agents could look like. People should be able to delegate work in seconds whether that's in app or outside of it.

## What changed in this fork

- Home shows approvals, live progress, history, and upcoming automations across all agents.
- Customizable floating tabs and a unified session drawer.
- Agent creation and quick switching without losing drafts.
- Shortcuts, Siri follow-ups, and Action Button support.
- Live Activity visual polish

## Stage 1 — Information architecture

I started by thinking about why I’d open OpenClaw on my phone. Sometimes I want to check on all my agents. Other times I know exactly who I want to talk to, or I’m trying to find a conversation from yesterday. I gave each of those tasks a clear place in the app.

**Home is the control center.** I put questions, approvals, and failed automations first because they may need a decision from me. Below that, I can see what’s running, what finished, and what’s scheduled next. The **+** menu lets me start a chat, schedule an automation, or create an agent from the same place.

**The active agent is one tap away.** Its avatar is the chat tab, so I can always see who I’m about to message. I can press and hold it to switch agents, or swipe between agents in a new chat without losing my draft.

**The tab bar adapts to my workflow.** I kept Home, chat, and More in fixed positions so they’re always easy to find. I built a custom tab bar so I can drag up to two pages out of More, reorder them, or drag them back. If I manage schedules every day, I can keep Automations next to chat.

**The sidebar is for finding conversations.** From any tab, I can search across agents or narrow the list to one agent’s active, snoozed, automation, or archived sessions. Filtering the list keeps my current chat open until I choose another conversation.

## Stage 2 — Native iOS integrations

Once I had the app laid out, I wanted to see how much I could do without opening it. I used App Intents to make agent actions available in Shortcuts and Siri. That lets people decide which agents they want close at hand and how those agents work together.

I kept **Ask Agent** silent so each shortcut can decide what to do with the reply. I built three shortcuts I can add to my Home Screen or assign to the Action Button.

1. **Ask a question and hear the answer.** I use **Dictate Text** to capture my question, **Ask Agent** to get the reply, and **Speak Text** to read it aloud.
2. **Hand work from one agent to another.** I pass the **Reply** from **Ask Agent** into **Send Message** for a second agent. For example, I can ask Research to summarize my notes, then ask a writing agent to turn that summary into a draft.
3. **Send a quick message.** I dictate a task and **Send Message** returns as soon as the Gateway accepts it. I can get back to what I was doing while the agent works.

For a conversation, I can say “Hey Siri, ask Research in OpenClaw” and ask follow-up questions in the same chat. While OpenClaw stays connected, a Live Activity can show progress and a reply preview on the Lock Screen or Dynamic Island. Tapping it opens the conversation with that agent.

## Key architectural decisions and implementation details

**Multi-agent state management.** I kept the active chat, sidebar filter, and Home feed independent. [RootSidebarModel](apps/ios/Sources/RootSidebarModel.swift) loads sessions across agents and merges live updates, so switching chats doesn’t hide work in progress.

**Customizable tab navigation.** I built a [SwiftUI tab bar](apps/ios/Sources/Design/PhoneTabBar.swift) with native Liquid Glass effects. As I drag Automations from More, the tabs shift to show where it will land. The app saves the new layout only when I drop it.

**App Intents as an integration layer.** I exposed agents and automations as `AppEntity` values so people can select them in Shortcuts. [Ask Agent and Ask with Follow-Ups](apps/ios/Sources/AppIntents/SendMessageIntent.swift) share the same messaging code. A future Home Screen widget could reuse [Run Automation](apps/ios/Sources/AppIntents/RunAutomationIntent.swift) to start a morning briefing with one tap.

**Background execution and task tracking.** With a live Gateway connection, [ShortcutChatRun](apps/ios/Sources/AppIntents/ShortcutChatRun.swift) uses the run ID to track progress and show the reply in a [Live Activity](apps/ios/Sources/LiveActivity/LiveActivityManager.swift). If that connection is unavailable, **Send Message** reuses the [share extension’s delivery code](apps/ios/ShareExtension/ShareGatewaySender.swift). It opens a temporary connection and closes it once the Gateway accepts the request. The agent keeps working, but the Live Activity stops at **Message sent**.

## What I left out and what I’d improve

**Home Screen widget.** I left out a widget showing which agents are working or need my attention. A delayed refresh could make a finished task look like it’s still running.

**A customizable Home.** I’d let people choose which parts of the OpenClaw Dashboard to bring into Home and arrange them around their workflow. Someone might put agent usage first, while I’d want upcoming meetings next to pending approvals. I’d also explore giving Activity its own tab for browsing history across agents.

**Discoverability of native integrations.** Shortcuts are powerful, but setting them up requires users to know what’s possible. I’d introduce a curated collection of ready-to-use shortcuts within OpenClaw, with guided setup for the Action Button, Siri, and Home Screen.

**Text-only interactions**. Messaging intents currently support text input and output. I’d extend them to support images, files, and other content passed between Shortcuts.

**New App Intents.** I’d expose more of OpenClaw’s controls and data to Shortcuts.

- **Contextual Agent** would let me switch agents when my iPhone changes focus/location. The Action Button shortcut could reach my work agent during Work Focus and my personal agent during Personal Focus.
- **Share Screen with Agent** would let me press the Action Button to send a screenshot to my agent and ask about what I’m seeing.
- **Get Agent Briefing** would summarize what my agents accomplished since my last check-in, what’s still pending, and what needs my attention.

**App performance.** The app sometimes feels sluggish, especially in chat. I’d add instrumentation across the app and start by profiling chat on my iPhone with Instruments. I’d measure how long it takes to open a chat and check for dropped frames while scrolling or streaming a reply.

## Assumptions, limitations, and known issues

- **Chat selection.** Messaging shortcuts use the agent’s main chat and leaving **Agent** blank uses whichever agent I’ve selected in OpenClaw when the shortcut runs.
- **Device authentication.** All four intents require authentication. This may introduce friction when using Siri or the Action Button while the phone is locked, but protects against unauthorized agent interactions
- **Switching Gateways.** A shortcut saved for a specific [agent](apps/ios/Sources/AppIntents/ShortcutAgent.swift) or [automation](apps/ios/Sources/AppIntents/RunAutomationIntent.swift) stops if I switch Gateways. I’d add an optional **Gateway** picker so each shortcut could connect directly to its chosen Gateway without changing the app’s active connection.
- **Background connectivity**. Ask Agent requires a live Gateway connection to retrieve replies. Unlike Send Message, it cannot fall back to the temporary connection.
