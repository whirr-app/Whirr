import AppModel
import Foundation
import Testing

@Suite struct PodcastShowNotesTests {
  @Test("notes with nothing to fold stay whole")
  func plainNotesStayWhole() {
    let notes = PodcastShowNotes("First paragraph.\n\nSecond paragraph.")
    #expect(notes.primary == "First paragraph.\n\nSecond paragraph.")
    #expect(notes.supplementary == nil)
  }

  @Test("a survey above a divider leaves the episode visible and the footer folded")
  func surveyBeforeEpisode() {
    let survey =
      "You know Goalhanger better than anyone, and we always love to hear from you. "
      + "Tell us how we can make it better in this audience survey. "
      + "It only takes around 10 minutes: https://www.questionpro.com/t/example?custom3=TRIS"
    let episode = "Can light spoil white wine?\n\nWine bottles might seem like simple containers."
    let appeal = "For more information about how you can support them, visit example.org/show"
    let notes = PodcastShowNotes(
      "\(survey)\n\n__________\n\n\(episode)\n\n\(appeal)\n\n---\n\nProducer: Someone")
    #expect(notes.primary == episode)
    #expect(notes.supplementary == "\(survey)\n\n\(appeal)\n\nProducer: Someone")
  }

  @Test("dividers around a sponsor and episode can share a paragraph")
  func inlineSponsorBeforeEpisode() {
    let notes = PodcastShowNotes("Sponsored by Acme.\n---\nThe episode.\n---\nCredits.")
    #expect(notes.primary == "The episode.")
    #expect(notes.supplementary == "Sponsored by Acme.\n\nCredits.")
  }

  @Test("standalone audience invitations fold without a divider")
  func audienceInvitations() {
    let episode = "Follow us into the lab to see how glass is made."
    let survey = "Please take our short listener survey."
    let notes = PodcastShowNotes("\(survey)\n\n\(episode)\n\nFollow us!")
    #expect(notes.primary == episode)
    #expect(notes.supplementary == "\(survey)\n\nFollow us!")
  }

  @Test("flattened feed dividers preserve linked sources and credits")
  func flattenedDividers() {
    var text = Self.linked("Read the study", to: "https://example.org/--------")
    text += AttributedString(" -------- Sponsored by Acme. __________ ")
    text += Self.linked("Credits", to: "https://example.org/team")
    let notes = PodcastShowNotes(text)
    #expect(notes.primary == "Read the study")
    #expect(notes.supplementary == "Sponsored by Acme.\n\nCredits")
    #expect(Self.linkedText(notes.primaryText) == ["Read the study→https://example.org/--------"])
    #expect(Self.linkedText(notes.supplementaryText) == ["Credits→https://example.org/team"])
    #expect(PodcastShowNotes("A --- B").primary == "A --- B")
  }

  @Test("a recurring citations heading stays with its sources after a credit list")
  func creditListEndsAtCitations() {
    let credits = "EPISODE CREDITS:\n\nReported by - Sam\n\nwith help from - Alex"
    let sources = "EPISODE CITATIONS:\n\nBooks -\n\nA book on snowflakes"
    let history = ShowNotesBoilerplate(descriptions: Array(repeating: "EPISODE CITATIONS:", count: 5))
    let notes = PodcastShowNotes("Snow.\n\n\(credits)\n\n\(sources)", boilerplate: history)
    #expect(notes.primary == "Snow.\n\n\(sources)")
    #expect(notes.supplementary == credits)
  }

  @Test("short social labels and production credits fold without swallowing a correction")
  func socialLinksAndCredits() {
    let book = "Our weekly newsletter and book"
    let history = ShowNotesBoilerplate(descriptions: Array(repeating: book, count: 5))
    let links = "Read:\n\n\(book)\n\nFollow:\n\n— Instagram\n\n— TikTok\n\nMerch:\n\nShow Shop\n\nSupport:\n\nShow+"
    let production = "This episode of A Show was hosted by Alex.\n\nMusic: Summer"
    let correction = "Correction: The figure was 12%."
    let notes = PodcastShowNotes(
      "The story.\n\n\(links)\n\n\(correction)\n\n\(production)", boilerplate: history)
    #expect(notes.primary == "The story.\n\n\(correction)")
    #expect(notes.supplementary == "\(links)\n\n\(production)")
  }

  @Test("a list of production roles can start without a divider")
  func productionRoles() {
    let roles = "Producer: Jo\n\nAssistant producer: Alex\n\nVideo Editor: Sam"
    let notes = PodcastShowNotes("The story.\n\n\(roles)")
    #expect(notes.primary == "The story.")
    #expect(notes.supplementary == roles)
  }

  @Test("a linked source list can sit between the description and a sponsor section")
  func resourcesBetweenDividers() {
    var text = AttributedString("The scale of the universe.\n\n---\n\nFind the discussion thread here: ")
    text += Self.linked("diagram", to: "https://example.org/diagram")
    text += AttributedString("\n\nMore reading:\n\n- A reference\n\n---\n\nOur newsletter")
    let notes = PodcastShowNotes(text)
    #expect(notes.primary.hasSuffix("More reading:\n\n- A reference"))
    #expect(Self.linkedText(notes.primaryText) == ["diagram→https://example.org/diagram"])
    #expect(notes.supplementary == "Our newsletter")
  }

  @Test("a video in citations survives the plug rule but explicit ads still fold")
  func citedVideo() {
    let citation = "Check out the video and bonus Q&A at example.org/watch"
    let body = "The story.\n\nEPISODE CITATIONS:\n\nVideos -\n\n\(citation)"
    let ads = "Check out example.org/deal with code DEAL.\n\nCheck out example.org/sponsor"
    let notes = PodcastShowNotes("\(body)\n\n\(ads)")
    #expect(notes.primary == body)
    #expect(notes.supplementary == ads)
  }

  @Test("a named guest in the middle of a repeated introduction stays visible")
  func namedGuestInRecurringIntro() {
    let ending = "as they answer all these questions and more in this week's edition of Question Time."
    let template = "Join Rory and Alastair \(ending)"
    let guest = "Rory and Alastair are joined by Alan \(ending)"
    let history = ShowNotesBoilerplate(descriptions: Array(repeating: template, count: 5))
    #expect(history.contains(paragraph: guest))
    let notes = PodcastShowNotes("The story.\n\n\(guest)\n\n---\n\nCredits", boilerplate: history)
    #expect(notes.primary == "The story.\n\n\(guest)")
  }

  @Test("a guest introduction survives similar recurring host copy")
  func guestIntroduction() {
    let template = "Join Tim and Jo as they answer all these questions and more in this week's show."
    let guest = "Join Tim and guest host Alex as they answer all these questions and more in this week's show."
    let history = ShowNotesBoilerplate(descriptions: Array(repeating: template, count: 5))
    #expect(history.contains(paragraph: guest))
    let repeated = PodcastShowNotes("The story.\n\n\(template)", boilerplate: history)
    #expect(repeated.supplementary == template)
    let notes = PodcastShowNotes("The story.\n\n\(guest)\n\n---\n\nCredits", boilerplate: history)
    #expect(notes.primary == "The story.\n\n\(guest)")
  }

  @Test("everything after the first content divider folds, and divider lines are dropped")
  func dividerFoldsTheRest() {
    let notes = PodcastShowNotes(
      "The episode.\n\nMore about it.\n\n__________\n\nJoin our newsletter.\n\n- - -\n\n"
        + "Instagram: @show\nTwitter: @show\n\n***\n\nProducer: Someone")
    #expect(notes.primary == "The episode.\n\nMore about it.")
    #expect(
      notes.supplementary
        == "Join our newsletter.\n\nInstagram: @show\nTwitter: @show\n\nProducer: Someone")
  }

  @Test("a divider on its own line inside a paragraph splits that paragraph")
  func dividerLineInsideParagraph() {
    let notes = PodcastShowNotes("The episode.\n————\nSponsor read.")
    #expect(notes.primary == "The episode.")
    #expect(notes.supplementary == "Sponsor read.")
  }

  @Test("ad paragraphs before any divider fold, keeping their order")
  func adPhrasesFold() {
    let notes = PodcastShowNotes(
      "This episode is sponsored by Acme.\n\nThe episode.\n\n"
        + "Use promo code SHOW for 10% off.\n\nMore about it.\n\n"
        + "Learn more about your ad choices. Visit megaphone.fm/adchoices")
    #expect(notes.primary == "The episode.\n\nMore about it.")
    #expect(
      notes.supplementary
        == "This episode is sponsored by Acme.\n\nUse promo code SHOW for 10% off.\n\n"
        + "Learn more about your ad choices. Visit megaphone.fm/adchoices")
  }

  @Test("a sponsor mentioned mid-sentence is content, not an ad")
  func sponsorMidSentenceIsContent() {
    let text = "We discuss the bill sponsored by Senator Smith."
    #expect(PodcastShowNotes(text).primary == text)
    #expect(PodcastShowNotes(text).supplementary == nil)
  }

  @Test("short dashes and ellipses are not dividers")
  func shortRunsAreNotDividers() {
    let text = "Part one.\n\n--\n\n...\n\nPart two."
    #expect(PodcastShowNotes(text).primary == text)
  }

  @Test("notes that would fold entirely stay whole, minus dividers")
  func neverFoldsEverything() {
    let notes = PodcastShowNotes("__________\n\nSponsored by Acme.\n\nFollow us.")
    #expect(notes.primary == "Sponsored by Acme.\n\nFollow us.")
    #expect(notes.supplementary == nil)
  }

  @Test("a trailing divider with nothing after it folds nothing")
  func trailingDividerFoldsNothing() {
    let notes = PodcastShowNotes("The episode.\n\n__________")
    #expect(notes.primary == "The episode.")
    #expect(notes.supplementary == nil)
  }

  @Test("the Rest Is Politics layout keeps only the episode's own paragraphs up front")
  func megaphoneShapedNotes() {
    let text = """
      Will scrapping the triple lock be electorally perilous for Burnham?

      Join Rory and Alastair as they answer all these questions and more.

      __________

      Go deeper into the world of The Rest Is Politics by signing up for our free newsletter HERE.

      Sponsored by Lloyds. Search Lloyds Corporate.

      __________

      Instagram: @restispolitics

      Producer: Evan Green
      """
    let notes = PodcastShowNotes(text)
    #expect(
      notes.primary
        == "Will scrapping the triple lock be electorally perilous for Burnham?\n\n"
        + "Join Rory and Alastair as they answer all these questions and more.")
    #expect(notes.supplementary?.hasPrefix("Go deeper") == true)
    #expect(notes.supplementary?.hasSuffix("Producer: Evan Green") == true)
  }

  @Test("a recurring paragraph folds wherever it sits, alongside divider and ad rules")
  func boilerplateUnionsWithSingleEpisodeRules() {
    let plug = "Join our newsletter for weekly extras."
    let history = (0..<5).map { "<p>Episode \($0) stands alone here.</p><p>\(plug)</p>" }
    let boilerplate = ShowNotesBoilerplate(descriptions: history)
    let notes = PodcastShowNotes(
      "\(plug)\n\nThe episode.\n\nUse promo code SHOW.\n\n____\n\nCredits.",
      boilerplate: boilerplate)
    #expect(notes.primary == "The episode.")
    #expect(notes.supplementary == "\(plug)\n\nUse promo code SHOW.\n\nCredits.")
  }

  @Test("the never-fold-everything guard holds when boilerplate is the whole note")
  func boilerplateNeverFoldsEverything() {
    let plug = "Join our newsletter for weekly extras."
    let boilerplate = ShowNotesBoilerplate(descriptions: Array(repeating: plug, count: 5))
    let notes = PodcastShowNotes(plug, boilerplate: boilerplate)
    #expect(notes.primary == plug)
    #expect(notes.supplementary == nil)
  }

  @Test("sponsor reads from Megaphone feeds fold on wording alone")
  func megaphoneSponsorReadsFold() {
    let reads = [
      "Brought to you by Plaud. Empire listeners can use code 'EMPIRE' to get a 10% discount on "
        + "their first order at this link: https://uk.plaud.ai/empire",
      "Try ZipRecruiter FOR FREE at\u{00A0}https://ziprecruiter.com/POLITICS",
      "Try Attio for free at attio.com/empire\u{00A0}",
      "Visit https://eightsleep.com/tripus and use the code TRIPUS for up to £200 off the new Pod 6",
      "Summer sale is here: get an annual membership for a third off with code SUMMER26.",
      "\u{2060}\u{2060}This episode is sponsored by eToro. As with all investing, your capital is "
        + "at risk.",
    ]
    for read in reads {
      let notes = PodcastShowNotes("The episode.\n\n\(read)")
      #expect(notes.primary == "The episode.", "\(read)")
      #expect(notes.supplementary == read, "\(read)")
    }
  }

  @Test("content that mentions codes, links, or a call to action stays up front")
  func contentLookalikesStay() {
    let paragraphs = [
      "What did we learn from this audience survey? Read the results at example.org/report.",
      "For more information about the study, visit example.org/research.",
      "Can a junior developer be replaced with code an AI wrote? We put it to the test.",
      "Read Jessica's original reporting at https://radiolab.org/stories/four-track-mind.",
      "Visit any ragtime festival and you will hear Bob Milne's name. Usually, Bob sticks to "
        + "playing piano for small groups of ragtime enthusiasts, but he recently caught the "
        + "attention of a neuroscientist, who wrote about it at example.com/bob-milne in a paper "
        + "that changed how we think about attention.",
      "Try to imagine playing four pieces of music at once.",
    ]
    for paragraph in paragraphs {
      let notes = PodcastShowNotes("The episode.\n\n\(paragraph)")
      #expect(notes.supplementary == nil, "\(paragraph)")
    }
  }

  @Test("a short credit line between two folded paragraphs folds with them")
  func sandwichedCreditFolds() {
    // Empire rotates its editor, so this line recurs too rarely for the show-wide signal.
    let notes = PodcastShowNotes(
      "The episode.\n\nSponsored by Plaud.\n\nEditor: Oli Ortega\n\n"
        + "Learn more about your ad choices. Visit podcastchoices.com/adchoices")
    #expect(notes.primary == "The episode.")
    #expect(
      notes.supplementary
        == "Sponsored by Plaud.\n\nEditor: Oli Ortega\n\n"
        + "Learn more about your ad choices. Visit podcastchoices.com/adchoices")
  }

  @Test("only labelled lines with folded paragraphs on both sides fold as credits")
  func sandwichNeedsBothNeighboursAndALabel() {
    let unlabelled = PodcastShowNotes(
      "The episode.\n\nSponsored by Plaud.\n\nPart 2 of 3.\n\nSponsored by Attio.")
    #expect(unlabelled.primary == "The episode.\n\nPart 2 of 3.")

    let oneSided = PodcastShowNotes(
      "The episode.\n\nSponsored by Plaud.\n\nEditor: Oli Ortega\n\nMore about it.")
    #expect(oneSided.primary == "The episode.\n\nEditor: Oli Ortega\n\nMore about it.")
  }

  @Test("a credit fold does not cascade down a run of short lines")
  func sandwichDoesNotCascade() {
    let notes = PodcastShowNotes(
      "The episode.\n\nSponsored by Plaud.\n\nEditor: Oli Ortega\n\nProducer: Anouska Lewis\n\n"
        + "Sponsored by Attio.")
    #expect(notes.primary == "The episode.\n\nEditor: Oli Ortega\n\nProducer: Anouska Lewis")
  }
}

// MARK: - Publisher sections

extension PodcastShowNotesTests {
  @Test("recurring resource links and timestamps survive both history and credit heuristics")
  func editorialSections() {
    let link = "Alex's book: https://example.org/books"
    let chapter = "(00:00) – Introduction"
    let history = ShowNotesBoilerplate(
      descriptions: Array(repeating: "EPISODE LINKS:\n\n\(link)\n\n\(chapter)", count: 20))
    let resources = "EPISODE LINKS:\n\n\(link)"
    let sponsors = "Sponsors:\n\nAcme: A new offer.\n\nGo to example.org/podcast"
    let chapters = "OUTLINE:\n\n\(chapter)\n\n(1:05:42) – Q&A"
    let contact = "Social links:\n\n– Twitter: https://example.org/feed"
    let text = "The story.\n\n---\n\n\(resources)\n\n\(sponsors)\n\n\(chapters)\n\n\(contact)"
    for sample in [ShowNotesBoilerplate.none, history] {
      let notes = PodcastShowNotes(text, boilerplate: sample)
      #expect(notes.primary == "The story.\n\n\(resources)\n\n\(chapters)")
      #expect(notes.supplementary == "\(sponsors)\n\n\(contact)")
    }
  }

  @Test("an opening sponsor block ends at ordinary prose even without a closing heading")
  func openingSponsorList() {
    let sponsors =
      "Sponsored by:\n\nCompany: A rotating offer.\n\nGo to https://example.org"
      + "\n\nAcme Tools\n\nBrand: Another offer."
    let story = "A story about the technology behind shopping."
    let notes = PodcastShowNotes("\(sponsors)\n\n\(story)")
    #expect(notes.primary == story)
    #expect(notes.supplementary == sponsors)
  }

  @Test("a single-line-break list keeps guest and sponsor hyperlinks on their own sides")
  func linkedSections() {
    var text = AttributedString("Guest resources:\n")
    text += Self.linked("Visit the archive", to: "https://example.org/guest")
    text += AttributedString("\nSponsored by:\n")
    text += Self.linked("Acme: Special offer", to: "https://example.org/ad")
    let notes = PodcastShowNotes(text)
    #expect(Self.linkedText(notes.primaryText) == ["Visit the archive→https://example.org/guest"])
    #expect(Self.linkedText(notes.supplementaryText) == ["Acme: Special offer→https://example.org/ad"])
  }

  @Test("recurring context, cautions and sources stay visible even in a footer")
  func importantContext() {
    let lines = [
      "This is episode five of the ocean series.",
      "Correction: The distance was 12 miles.",
      "Content warning: Strong language.",
      "Read the independent committee report here.",
      "Find out more about the emergency briefing here.",
      "00:00 Introduction",
      "Previously on the show",
    ]
    let content = lines.joined(separator: "\n\n")
    let history = ShowNotesBoilerplate(descriptions: Array(repeating: content, count: 20))
    let notes = PodcastShowNotes(
      "The story.\n\n---\n\nSponsored by Acme.\n\n\(content)\n\nFollow us!", boilerplate: history)
    #expect(notes.primary == "The story.\n\n\(content)")
    #expect(notes.supplementary == "Sponsored by Acme.\n\nFollow us!")
  }

  @Test("a full episode guest matters even when introduced in a sign-up paragraph")
  func guestInPromotion() {
    let guest = "To hear the full episode, which includes an interview with Sue, sign up here."
    let offer = "To hear the full episode, sign up here."
    let notes = PodcastShowNotes("The story.\n\n\(guest)\n\n\(offer)")
    #expect(notes.primary == "The story.\n\n\(guest)")
    #expect(notes.supplementary == offer)
  }
}

// MARK: - Links

extension PodcastShowNotesTests {
  private static func linkedText(_ text: AttributedString?) -> [String] {
    guard let text else { return [] }
    return text.runs.compactMap { run in
      run.link.map { "\(String(text[run.range].characters))→\($0.absoluteString)" }
    }
  }

  private static func linked(_ text: String, to url: String) -> AttributedString {
    var linked = AttributedString(text)
    linked.link = URL(string: url)
    return linked
  }

  @Test("links stay with their paragraph whether it stays up front or folds")
  func linksSurviveFolding() {
    var notes = AttributedString("The episode with ")
    notes += Self.linked("a guest", to: "https://guest.example")
    notes += AttributedString(".\n\nSponsored by ")
    notes += Self.linked("Acme", to: "https://acme.example/show")
    notes += AttributedString(".")
    let folded = PodcastShowNotes(notes)
    #expect(folded.primary == "The episode with a guest.")
    #expect(folded.supplementary == "Sponsored by Acme.")
    #expect(Self.linkedText(folded.primaryText) == ["a guest→https://guest.example"])
    #expect(Self.linkedText(folded.supplementaryText) == ["Acme→https://acme.example/show"])
  }

  @Test("a paragraph split at a divider line keeps the links on each side")
  func linksSurviveDividerSplit() {
    var notes = Self.linked("Episode page", to: "https://show.example/1")
    notes += AttributedString("\n———\n")
    notes += Self.linked("Newsletter", to: "https://show.example/news")
    let split = PodcastShowNotes(notes)
    #expect(split.primary == "Episode page")
    #expect(split.supplementary == "Newsletter")
    #expect(Self.linkedText(split.primaryText) == ["Episode page→https://show.example/1"])
    #expect(Self.linkedText(split.supplementaryText) == ["Newsletter→https://show.example/news"])
  }

  @Test("the plain-text initialiser and the attributed one fold identically")
  func plainAndAttributedAgree() {
    let text =
      "The episode.\n\nSponsored by Plaud.\n\nEditor: Oli Ortega\n\n"
      + "Learn more about your ad choices. Visit podcastchoices.com/adchoices"
    #expect(PodcastShowNotes(text) == PodcastShowNotes(AttributedString(text)))
  }
}
