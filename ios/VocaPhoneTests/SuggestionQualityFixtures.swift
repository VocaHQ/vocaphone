import Foundation

/// What the quality test types: messages in the way people write them on a
/// phone, made up for this test. They were written before the ranking was
/// tuned and are not used to tune it.
enum SuggestionQualityFixtures {
    static let sentences = """
    Are we still on for dinner tomorrow?
    I'm running a little late, sorry about that.
    Can you pick up some milk on the way home?
    That was one of the best movies I've seen this year.
    Do you know if the store is open on Sunday?
    We should probably leave before six.
    I don't think I can make it tonight.
    Thanks for letting me know, I really appreciate it.
    My phone died right after you called.
    What are you doing this weekend?
    It's going to rain again on Friday.
    She said she would send the photos later.
    I forgot my keys at the office.
    Let me check my calendar and get back to you.
    The kids are already asleep.
    Did you see the message from your sister?
    I have a dentist appointment at three.
    We're almost there, just looking for parking.
    You were right about the restaurant.
    He hasn't answered any of my calls.
    Could you help me move the couch on Saturday?
    I just finished the report and sent it over.
    How long will it take to get to the airport?
    They cancelled the flight because of the snow.
    I'll bring dessert if you want.
    Please remember to lock the back door.
    Everything looks good to me.
    We haven't decided where to stay yet.
    There were so many people at the concert.
    Is there anything else we need for the party?
    I was thinking about you this morning.
    The meeting moved to Thursday afternoon.
    Sorry, I didn't mean to wake you up.
    What do you think about this color?
    My mother wants to know when you're coming.
    I can't find the charger anywhere.
    You should try the new coffee place downtown.
    It took me two hours to get home.
    Give me five minutes and I'll call you.
    The doctor said it was nothing serious.
    We could watch something on television instead.
    I love the picture you posted yesterday.
    Have you talked to your brother lately?
    Our neighbor is having a party tonight.
    I need to buy a present for my father.
    That sounds great, see you there.
    The internet has been slow all day.
    Maybe we can meet for lunch next week.
    I promise I won't tell anyone.
    Where did you put the scissors?
    She works at the hospital near the station.
    It would be nice to see everyone again.
    The package should arrive before Wednesday.
    I'm not sure what happened to the other one.
    They told us to wait outside.
    Happy birthday, I hope you have a wonderful day!
    Who is picking up the children today?
    I would like to change my order.
    We had breakfast by the river.
    Don't forget to bring your passport.
    The train leaves at half past seven.
    I haven't eaten anything since this morning.
    You can park behind the building.
    What's the name of that song?
    My boss asked me to work late again.
    The weather is beautiful here.
    I think someone left the lights on.
    We need more chairs for the garden.
    He is feeling much better now.
    Could we talk about it when I get back?
    I'm so proud of you!
    There is a problem with my account.
    She couldn't believe how cheap it was.
    Let's take a different road next time.
    The baby finally started walking.
    I already paid for the tickets.
    Send me your address and I'll come over.
    Nobody told me the plans had changed.
    You look great in that picture.
    We spent the whole afternoon at the beach.
    """
    .split(separator: "\n")
    .map { $0.trimmingCharacters(in: .whitespaces) }

    /// A slip inside the start of a word, and the word that was being typed.
    static let slipsInAPrefix: [(typed: String, meant: String)] = [
        ("tomprr", "tomorrow"), ("tomirr", "tomorrow"), ("restuar", "restaurant"),
        ("resraur", "restaurant"), ("appoim", "appointment"), ("apoint", "appointment"),
        ("definat", "definitely"), ("defini", "definitely"), ("becais", "because"),
        ("becsu", "because"), ("diffet", "different"), ("differr", "different"),
        ("beautu", "beautiful"), ("beuti", "beautiful"), ("mornong", "morning"),
        ("morm", "morning"), ("weekemd", "weekend"), ("wekee", "weekend"),
        ("aftermo", "afternoon"), ("aftrn", "afternoon"), ("somethong", "something"),
        ("somrth", "something"), ("eveyt", "everything"), ("everyrh", "everything"),
        ("probsb", "probably"), ("proably", "probably"), ("yestr", "yesterday"),
        ("yesyer", "yesterday"), ("birthfa", "birthday"), ("brithd", "birthday"),
        ("informa", "information"), ("infprm", "information"), ("remebe", "remember"),
        ("rememver", "remember"), ("actuslly", "actually"), ("actuak", "actually"),
        ("messsa", "message"), ("messaf", "message"), ("importsn", "important"),
        ("imprt", "important"), ("togethrr", "together"), ("togrth", "together"),
        ("questu", "question"), ("quesion", "question"), ("thourg", "through"),
        ("throuh", "through"), ("experie", "experience"), ("expereien", "experience"),
        ("interedt", "interested"), ("intrest", "interested"),
    ]

    /// Whole words mistyped, and the word that was meant.
    static let typos: [(typed: String, meant: String)] = [
        ("teh", "the"), ("adn", "and"), ("taht", "that"), ("waht", "what"),
        ("wiht", "with"), ("yoi", "you"), ("tge", "the"), ("thst", "that"),
        ("hsve", "have"), ("jist", "just"), ("kmow", "know"), ("tume", "time"),
        ("peopke", "people"), ("abput", "about"), ("woukd", "would"),
        ("shoukd", "should"), ("becuase", "because"), ("recieve", "receive"),
        ("tommorow", "tomorrow"), ("freind", "friend"), ("beleive", "believe"),
        ("seperate", "separate"), ("definately", "definitely"), ("wierd", "weird"),
        ("untill", "until"), ("thier", "their"), ("reallu", "really"),
        ("tonigjt", "tonight"), ("dinnrr", "dinner"), ("somone", "someone"),
        ("agian", "again"), ("alwyas", "always"), ("befoer", "before"),
        ("familt", "family"), ("schoil", "school"), ("hapoy", "happy"),
        ("mroning", "morning"), ("plase", "please"), ("thabks", "thanks"),
        ("sorru", "sorry"), ("wprk", "work"), ("nught", "night"),
        ("beautful", "beautiful"), ("goimg", "going"), ("comming", "coming"),
        ("littel", "little"), ("anyhting", "anything"), ("evrything", "everything"),
        ("probaly", "probably"), ("diferent", "different"),
    ]
}
