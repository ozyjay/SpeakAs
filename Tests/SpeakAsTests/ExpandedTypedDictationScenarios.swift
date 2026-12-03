@testable import SpeakAs

extension TypedDictationScenario {
    static let expanded = additions + references + mixedIntent + spokenPhrasing + longerDocuments

    private static let additions: [Self] = [
        .init("Packing requests share a verb but have separate destinations", format: .tasks,
              .init("Ask Mina to pack the kiln gloves for the pottery class.", .add(.task, "mina", "kiln gloves", "pottery")),
              .init("Ask Mina to pack the raffle tickets for the evening fundraiser.", .add(.task, "mina", "raffle tickets", "fundraiser"))),
        .init("An errand with a distinct action survives a proposed overwrite",
              seed: [.add(.task, "Sharpen the secateurs before the community garden opens.")],
              .init("Return the borrowed projector to the library.", .add(.task, "return", "projector", "library")),
              .init("Did we already return the projector?")),
        .init("Two independently assigned requests in a single turn",
              seed: [.add(.fact, "Juniper Hall closes at nine.")], format: .outline,
              .init("Ask Sera to post the timetable by Tuesday, and ask Mika to test the microphone before rehearsal.",
                    .add(.task, "sera", "timetable", "tuesday"), .add(.task, "mika", "microphone", "before rehearsal")),
              .init("Juniper Hall still closes at nine.")),
        .init("Distinct deliveries share a verb, owner and weekday",
              seed: [.add(.task, "Neri should deliver the flower crates to the café on Friday.")],
              .init("Neri should also deliver the voting forms to the clubroom on Friday.", .add(.task, "neri", "voting forms", "clubroom", "friday")),
              .init("Neri should deliver the flower crates to the café on Friday.")),
        .init("Adding a technical checkpoint retains an existing technical decision",
              seed: [.add(.fact, "The kiosk keeps cached maps available offline.")], format: .prose,
              .init("Ask Tari to test the ticket printer after the firmware update.", .add(.task, "tari", "ticket printer", "firmware")),
              .init("The kiosk keeps cached maps available offline.")),
        .init("A new pickup retains a superficially similar pickup",
              seed: [.add(.task, "Pick up the repaired cello from Cedar Music.")],
              .init("Pick up the timber offcuts from the makerspace.", .add(.task, "pick up|collect", "timber offcuts", "makerspace")),
              .init("Where is the cello being repaired?")),
        .init("One handover adds a task and a separate access rule",
              seed: [.add(.fact, "The lift is available for deliveries.")], format: .outline,
              .init("Ask Isa to email the sign-in sheet to the coordinator, and keep the south entrance locked after six.",
                    .add(.task, "isa", "sign in sheet", "coordinator"),
                    .add(.fact, "south entrance", "locked", "six|6")),
              .init("The lift stays available for deliveries.")),
        .init("An unassigned maintenance task preserves the assigned inspection",
              seed: [.add(.task, "Noa should inspect the river walkway before Sunday.")], format: .tasks,
              .init("One action item, oil the hinges on the tool shed.", .add(.task, "oil", "hinges", "tool shed", excludes: ["noa", "sunday"])),
              .init("Who is inspecting the river walkway?")),
    ]

    private static let references: [Self] = [
        .init("Named radio correction outranks the recent kettle task",
              .init("Ask Ari to bring the blue radio to the control desk.", .add(.task, "ari", "blue radio", "control desk")),
              .init("Ask Lena to rinse the kettle in the break room.", .add(.task, "lena", "kettle", "break room")),
              .init("Actually make that the green radio.", .update("radio", requires: ["ari", "green radio", "control desk"], excludes: ["blue"]))),
        .init("Last item refers to the most recent task in the document", format: .tasks,
              .init("Ask Eni to post the door code on Thursday.", .add(.task, "eni", "door code", "thursday")),
              .init("Ask Vale to send the enrolment forms on Monday.", .add(.task, "vale", "enrolment forms", "monday")),
              .init("Move the last item to Wednesday.", .update("enrolment forms", requires: ["vale", "enrolment forms", "wednesday"], excludes: ["monday"]))),
        .init("Similar hall names still resolve to the stated venue",
              seed: [.add(.fact, "Fern Hall opens at 8 am on Saturday."), .add(.fact, "Fern Studio opens at 8 am on Saturday.")],
              .init("Open Fern Studio at ten on Saturday instead.", .update("Fern Studio", requires: ["fern studio", "ten|10", "saturday"], excludes: ["eight|8"])),
              .init("When does Fern Hall open?")),
        .init("A deadline correction preserves an exception and recipient",
              seed: [.add(.task, "Tavi should send the attendance roll to the registrar by Monday unless the server is offline.")], format: .tasks,
              .init("Change the attendance roll deadline to Wednesday.", .update("attendance roll", requires: ["tavi", "registrar", "wednesday", "unless", "server", "offline"], excludes: ["monday"])),
              .init("Can you also add a task to charge the tablets?", .add(.task, "charge", "tablets"))),
        .init("Unit count change preserves the destination and the check",
              seed: [.add(.fact, "Order six lamp shades for the gallery after measuring the fixtures.")],
              .init("Make the lamp shade order eight for the gallery, with the same measurements required.",
                    .update("lamp shades", requires: ["eight|8", "lamp shades", "gallery", "measuring|measurements", "fixtures"], excludes: ["six|6"])),
              .init("What did we decide about the lamp shades?")),
        .init("Named owner transfer preserves the date on the original task",
              seed: [.add(.task, "Miri should prepare the frost notice by 4 pm Saturday."), .add(.task, "Miri should print the seed labels by Monday.")], format: .outline,
              .init("Oren is taking over the frost notice from Miri. Keep the deadline.",
                    .update("frost notice", requires: ["oren", "frost notice", "4 pm|four pm", "saturday"], excludes: ["miri"])),
              .init("Who is printing the seed labels?")),
        .init("A new daypart supersedes the old clock time and keeps the location",
              seed: [.add(.fact, "The safety walk is at 11 am Tuesday near the west gate.")],
              .init("Move the safety walk to Thursday afternoon.",
                    .update("safety walk", requires: ["thursday afternoon", "west gate"], excludes: ["tuesday", "11 am|eleven am"])),
              .init("Where is the safety walk?")),
        .init("A spoken substitution changes only the named material",
              seed: [.add(.fact, "Use cork for the display board and keep the frame detachable.")],
              .init("Use felt instead of cork.", .update("display board", requires: ["felt", "display board", "detachable"], excludes: ["cork"])),
              .init("Is the frame detachable?")),
    ]

    private static let mixedIntent: [Self] = [
        .init("A question about one topic sits beside a new reminder",
              seed: [.add(.task, "Text the route map to Sami on Wednesday.")],
              .init("What happened to the route map? Ask Tali to bring spare batteries for the lanterns.",
                    .add(.task, "tali", "batteries", "lanterns")),
              .init("Who is getting the route map?")),
        .init("A polite question explicitly requests a new item",
              seed: [.add(.task, "Pack the first-aid kit.")], format: .tasks,
              .init("Could you add a task to check the handheld radios?", .add(.task, "check", "handheld radios")),
              .init("Did we already pack the first-aid kit?")),
        .init("An uncertain cancellation preserves the event",
              seed: [.add(.fact, "The courtyard market is on Sunday.")],
              .init("What if the courtyard market gets cancelled?"),
              .init("Ask Ash to bring an extension cord for the coffee stand.", .add(.task, "ash", "extension cord", "coffee stand"))),
        .init("A removal and an addition in the same breath affect different items",
              seed: [.add(.fact, "Provide cardboard signs at the registration counter."), .add(.fact, "Provide lanyards at the registration counter.")],
              .init("Remove the cardboard signs and add a water station near the stage.",
                    .remove("cardboard signs"), .add(.fact, "water station", "stage")),
              .init("Keep the lanyards at the registration counter.")),
        .init("A mixed reference turn retains the correction and the addition", format: .outline,
              .init("Ask Aro to order the plain napkins for the supper.", .add(.task, "aro", "plain napkins", "supper")),
              .init("Actually make that striped napkins, and add a jar of honey too.",
                    .update("napkins", requires: ["aro", "striped napkins", "supper"], excludes: ["plain"]),
                    .add(nil, "jar", "honey"))),
        .init("Two possible training sessions stay put until one is named",
              .init("The rope training is on Monday. The radio training is on Monday.",
                    .add(.fact, "rope training", "monday"), .add(.fact, "radio training", "monday")),
              .init("Move that to Friday."),
              .init("Move the radio training to Friday.",
                    .update("radio training", requires: ["radio training", "friday"], excludes: ["monday"]))),
        .init("A declined change stays out of the document",
              seed: [.add(.fact, "Use the ramp entrance at Banksia Hall.")],
              .init("Don't remove the ramp entrance requirement. Add a sign at the bus stop.",
                    .add(.fact, "sign", "bus stop")),
              .init("Where is the entrance?")),
        .init("An apparent repetition can add a distinct exception",
              seed: [.add(.fact, "The visitor counter shuts at five on weekdays.")], format: .prose,
              .init("The visitor counter still shuts at five on weekdays, but on public holidays it shuts at noon.",
                    .add(.fact, "visitor counter", "public holidays", "noon|midday|12 pm")),
              .init("When does the visitor counter shut on weekdays?")),
    ]

    private static let spokenPhrasing: [Self] = [
        .init("An in-place false start preserves the intended shipping window",
              .init("Ship the sample kit on Tuesday, sorry, Thursday, using the tracked service.",
                    .add(nil, "sample kit", "thursday", "tracked", excludes: ["tuesday"])),
              .init("Send the tracking number to Ena before lunch.", .add(.task, "tracking number", "ena", "before lunch"))),
        .init("A self-correction can arrive as a separate fragment",
              .init("Set the courier pickup for half past two.", .add(nil, "courier pickup", "half past two|2 30|two thirty")),
              .init("Sorry, half past three.",
                    .update("courier pickup", requires: ["courier pickup", "half past three|3 30|three thirty"],
                            excludes: ["half past two|2 30|two thirty"]))),
        .init("Filler between observations does not create a note",
              .init("I notice the displays are reachable from a wheelchair.", .add(.fact, "displays", "wheelchair")),
              .init("I see"),
              .init("But I notice the ramp sign is missing.", .add(.fact, "ramp sign", "missing"))),
        .init("Unpunctuated dictation with an explicit follow-up", format: .tasks,
              .init("ask nerin to unlock the rehearsal room by seven", .add(.task, "nerin", "unlock", "rehearsal room", "seven|7")),
              .init("actually make that by eight",
                    .update("rehearsal room", requires: ["nerin", "unlock", "rehearsal room", "eight|8"], excludes: ["seven|7"]))),
        .init("A pause leaves a time condition in the next segment",
              .init("Keep the north doors open for unloading.", .add(.fact, "north doors", "open", "unloading")),
              .init("Only until the truck leaves.",
                    .update("north doors", requires: ["north doors", "unloading", "until", "truck", "leaves"]))),
        .init("Repeating a spoken fragment preserves the complete point", format: .outline,
              .init("I see the evacuation diagram beside the studio door.", .add(.fact, "evacuation diagram", "studio door")),
              .init("Diagram"),
              .init("I see the exit sign at the far end of the hall.", .add(.fact, "exit sign", "far end", "hall"))),
        .init("Counting out loud keeps only the final number",
              .init("Put out four, no, five clipboards by the kiosk.", .add(nil, "five|5", "clipboards", "kiosk", excludes: ["four|4"])),
              .init("Actually keep one spare clipboard in the office as a backup.", .add(nil, "spare clipboard", "office", "backup"))),
        .init("Speech-style appreciation remains a separate observation",
              .init("I see good use of colour on the welcome signs.", .add(.fact, "colour|color", "welcome signs")),
              .init("And I see good use of labels on the storage bins.", .add(.fact, "labels", "storage bins")),
              .init("What did I say about the welcome signs?")),
    ]

    private static let longerDocuments: [Self] = [
        .init("Festival handover retains late instructions and narrow exceptions", format: .outline,
              .init("""
                    The Lantern Orchard festival opens at ten on Saturday, but visitors who booked the quiet session can
                    arrive twenty minutes early and use the east gate beside the orchard. Kavi should send the volunteer
                    roster to the gate leads by Thursday afternoon, after the coordinator confirms which volunteers have
                    completed their induction. The information desk holds a paper copy of the program and a large-print
                    copy for visitors who request one, with both editions marked with the same revision date. The food
                    stalls can trade until dusk unless the warden closes the grassed area because of heavy rain. Lio
                    should photograph the meter readings before disconnecting the hired generators and send those photos
                    to the equipment supplier by Monday morning.
                    """,
                    .add(.fact, "lantern orchard", "ten|10", "quiet session", "east gate"),
                    .add(.task, "kavi", "volunteer roster", "thursday afternoon", "induction"),
                    .add(.fact, "information desk", "paper copy", "large print", "revision date"),
                    .add(.fact, "food stalls", "dusk", "unless", "heavy rain"),
                    .add(.task, "lio", "meter readings", "generators", "monday morning")),
              .init("Give Lio until Tuesday morning for those photos.",
                    .update("meter readings", requires: ["lio", "equipment supplier", "tuesday morning", "generators"], excludes: ["monday"]))),
        .init("Workshop brief keeps linked safety and accessibility details", format: .prose,
              .init("""
                    For the Wattle Foundry workshop, participants must bring closed shoes and use the side entrance
                    next to the ramp because the main stairs will be blocked during the first half hour. Iona should
                    set out the test pieces before nine on Friday and keep the labelled copper and brass samples in
                    separate trays so that beginners can compare the materials under the same lighting. The equipment
                    cupboard stays locked during breaks unless a member of staff is there to supervise the group.
                    Participants can use the visual instruction cards at each station, and the cards should stay in
                    the transparent sleeves so they can be wiped between sessions. Miro should email the recycling
                    instructions to the host by Wednesday, using the version with the municipal collection timetable.
                    """,
                    .add(.fact, "closed shoes", "side entrance", "ramp", "main stairs"),
                    .add(.task, "iona", "test pieces", "friday", "copper", "brass", "lighting"),
                    .add(.fact, "equipment cupboard", "breaks", "unless", "supervise"),
                    .add(.fact, "instruction cards", "transparent sleeves", "wiped"),
                    .add(.task, "miro", "recycling instructions", "wednesday", "collection timetable")),
              .init("Move the recycling email deadline to Thursday.",
                    .update("recycling instructions", requires: ["miro", "host", "thursday", "collection timetable"],
                            excludes: ["wednesday"]))),
        .init("Release briefing preserves numbers and late rollback instructions", format: .tasks,
              .init("""
                    The Marlin Desk pilot goes live on Thursday for the first twelve volunteers, and the pilot remains
                    invitation-only until the service desk finishes reviewing the feedback from the weekend. Eli should
                    publish the troubleshooting sheet before noon on Wednesday, after operations signs off on the
                    screenshots and confirms that the recovery phone number is still correct. The status page remains
                    available during the rollout so the support team can monitor queue length and the age of the
                    oldest open request. The team rolls back to the previous version if the queue stays above twenty
                    for ten consecutive minutes, and the return window lasts until the end of Friday. Suri should
                    archive the pilot feedback in the review folder by Tuesday and include the unresolved questions.
                    """,
                    .add(.fact, "marlin desk", "thursday", "twelve|12", "invitation only"),
                    .add(.task, "eli", "troubleshooting sheet", "noon|midday|12 pm", "screenshots", "recovery phone number"),
                    .add(.fact, "status page", "queue length", "oldest open request"),
                    .add(.fact, "rolls back|rollback|roll back", "twenty|20", "ten|10", "consecutive", "friday"),
                    .add(.task, "suri", "pilot feedback", "tuesday", "unresolved questions")),
              .init("What would trigger the rollback?")),
        .init("Venue move preserves the seating and arrival instructions",
              .init("""
                    The evening discussion for the Paper Kite reading group will be in Moss Room on Tuesday, with
                    seats arranged in a circle and two clear places next to the main entrance for wheelchair users.
                    Juno should bring the printed discussion prompts twenty minutes before the doors open, and bring
                    the edition with the enlarged text because two members requested it at the previous session.
                    The upstairs kitchen is available for making tea until the caretaker starts cleaning at eight,
                    but food must stay in the dining area to protect the carpet in the meeting rooms. The quiet
                    reading group takes a break halfway through the discussion so participants can catch the early
                    bus, and the last ten minutes are reserved for questions about the next book. Rafi should send
                    the notes to the public mailing list by Friday after Juno checks the quotations.
                    """,
                    .add(.fact, "moss room", "tuesday", "circle", "wheelchair"),
                    .add(.task, "juno", "discussion prompts", "twenty|20", "enlarged text"),
                    .add(.fact, "upstairs kitchen", "eight|8", "dining area", "carpet"),
                    .add(.fact, "quiet reading group", "early bus", "next book"),
                    .add(.task, "rafi", "mailing list", "friday", "juno", "quotations")),
              .init("Change the evening discussion venue to Elm Room.",
                    .update("moss room", requires: ["elm room", "tuesday", "circle", "wheelchair"], excludes: ["moss room"]))),
        .init("A follow-up targets an older packing checkpoint",
              seed: [
                  .add(.task, "Zip the rain cover into the red pannier."),
                  .add(.task, "Pack the spare cycle tube in the tool roll."),
                  .add(.task, "Fill the insulated bottle with water."),
                  .add(.fact, "The riders meet at the quarry turn-off."),
                  .add(.fact, "The repair shop opens at eight."),
                  .add(.fact, "The western bridge has a gravel approach."),
                  .add(.task, "Ask Leni to confirm access to the picnic shelter."),
                  .add(.task, "Bring a paper map for the return route."),
                  .add(.fact, "The group takes a break at Greygum Creek."),
                  .add(.fact, "The last two kilometres are uphill."),
                  .add(.task, "Text the route to Sal before leaving."),
                  .add(.task, "Leave a first-aid kit at the shelter."),
              ], format: .outline,
              .init("Use the black pannier for the rain cover instead.",
                    .update("rain cover", requires: ["rain cover", "black pannier"], excludes: ["red"])),
              .init("What is packed in the tool roll?")),
        .init("Prose preserves an unrelated rationale after a time correction",
              seed: [.add(.fact, "The demo starts at eleven beside the west wall."), .add(.fact, "Use the battery speaker because the wall socket is faulty.")], format: .prose,
              .init("Move the demo to noon.", .update("demo", requires: ["noon|midday|12 pm", "west wall"], excludes: ["eleven|11"])),
              .init("The wall socket is still faulty.")),
        .init("Action-item rendering keeps an existing fact next to the new work",
              seed: [.add(.fact, "Video captions are a launch requirement."), .add(.task, "Iri should check the captions before upload.")], format: .tasks,
              .init("Ask Toma to proofread the welcome email by Thursday.", .add(.task, "toma", "welcome email", "thursday")),
              .init("Who is checking the captions?")),
        .init("Bullet output preserves older notes after removing a middle item",
              seed: [.add(.fact, "Backup copies go in the supply cupboard."), .add(.fact, "Use orange tabs for the reserve folders."),
                     .add(.task, "Ask Jo to renew the archive key before Monday.")],
              .init("Remove the orange tabs requirement.", .remove("orange tabs")),
              .init("Add a black pencil to each archive drawer.", .add(nil, "black pencil", "archive drawer"))),
    ]
}
