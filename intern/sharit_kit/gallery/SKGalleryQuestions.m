/* SPDX-FileCopyrightText: 2026 SHARiT
 *
 * SPDX-License-Identifier: GPL-2.0-or-later */

/** \file
 * \ingroup sharit_kit_gallery
 *
 * The open design questions of Classic Touch, put to the user on the iPad where the answer can
 * be seen and felt (the plan: each before the part it governs is built, all by Gate 2).
 *
 * Each card: what is asked, the recommendation, a live demo where one helps, answer buttons and
 * a note. Answers are saved at once to `Documents/sharit_gallery_answers.json` (question id →
 * answer, note, time), read back from the device during development.
 */

#import <UIKit/UIKit.h>

#import "../SKButton.h"
#import "../SKColorViews.h"
#import "../SKHaptics.h"
#import "../SKLabel.h"
#import "../SKNumberField.h"
#import "../SKSegmented.h"
#import "../SKSwitch.h"
#import "../SKTextField.h"
#import "../SKTheme.h"
#import "SKGallery.h"

#if !__has_feature(objc_arc)
#  error "sharit_kit must be compiled with -fobjc-arc"
#endif

NSString *SKGalleryAnswersPath(void)
{
  return [NSHomeDirectory() stringByAppendingPathComponent:
                                @"Documents/sharit_gallery_answers.json"];
}

static NSMutableDictionary *load_answers(void)
{
  NSData *data = [NSData dataWithContentsOfFile:SKGalleryAnswersPath()];
  NSMutableDictionary *answers = nil;
  if (data) {
    answers = [NSJSONSerialization JSONObjectWithData:data
                                              options:NSJSONReadingMutableContainers
                                                error:nil];
  }
  return [answers isKindOfClass:NSMutableDictionary.class] ? answers :
                                                             [NSMutableDictionary dictionary];
}

static void save_answer(NSString *question, NSString *answer, NSString *note)
{
  NSMutableDictionary *answers = load_answers();
  NSMutableDictionary *entry = [answers[question] mutableCopy] ?: [NSMutableDictionary dictionary];
  if (answer) {
    entry[@"answer"] = answer;
  }
  if (note) {
    entry[@"note"] = note;
  }
  NSISO8601DateFormatter *f = [[NSISO8601DateFormatter alloc] init];
  entry[@"time"] = [f stringFromDate:NSDate.date];
  answers[question] = entry;
  NSData *data = [NSJSONSerialization dataWithJSONObject:answers
                                                 options:NSJSONWritingPrettyPrinted |
                                                         NSJSONWritingSortedKeys
                                                   error:nil];
  [data writeToFile:SKGalleryAnswersPath() atomically:YES];
}

static SKEnumItem *opt(NSString *identifier, NSString *name)
{
  return [SKEnumItem itemWithIdentifier:identifier name:name icon:nil];
}

static SKLabel *text(NSString *s, SKLabelStyle style)
{
  SKLabel *l = [SKLabel labelWithText:s icon:nil];
  l.style = style;
  l.numberOfLines = 0;
  return l;
}

/** One question card. `demo` may be nil. */
static UIView *card(NSString *identifier,
                    NSString *tag,
                    NSString *question,
                    NSString *explanation,
                    NSString *recommendation,
                    NSArray<SKEnumItem *> *options,
                    UIView *demo)
{
  NSDictionary *saved = load_answers()[identifier];

  UIStackView *stack = [[UIStackView alloc] init];
  stack.axis = UILayoutConstraintAxisVertical;
  stack.spacing = 10.0;
  stack.layoutMarginsRelativeArrangement = YES;
  stack.directionalLayoutMargins = NSDirectionalEdgeInsetsMake(16, 16, 16, 16);
  stack.backgroundColor = SKTheme.section;
  stack.layer.cornerRadius = SKTheme.sectionCornerRadius;
  stack.layer.cornerCurve = kCACornerCurveContinuous;

  [stack addArrangedSubview:text([NSString stringWithFormat:@"%@  ·  %@", tag, question],
                                 SKLabelStyleTitle)];
  [stack addArrangedSubview:text(explanation, SKLabelStyleSecondary)];
  if (recommendation.length) {
    [stack addArrangedSubview:text([@"Recommended: " stringByAppendingString:recommendation],
                                   SKLabelStyleBody)];
  }
  if (demo) {
    [stack addArrangedSubview:demo];
  }

  SKSegmentedControl *answer = [[SKSegmentedControl alloc] initWithItems:options];
  answer.accessibilityLabel = [NSString stringWithFormat:@"Answer: %@", question];
  answer.selectedIndex = -1;
  if ([saved[@"answer"] isKindOfClass:NSString.class]) {
    answer.selectedIdentifier = saved[@"answer"];
  }
  __weak SKSegmentedControl *weak_answer = answer;
  [answer addAction:[UIAction actionWithHandler:^(UIAction *action) {
            save_answer(identifier, weak_answer.selectedIdentifier, nil);
          }]
      forControlEvents:UIControlEventValueChanged];
  [stack addArrangedSubview:answer];

  SKTextField *note = [[SKTextField alloc] init];
  note.placeholder = @"A note (optional)";
  note.accessibilityLabel = [NSString stringWithFormat:@"Note on %@", tag];
  if ([saved[@"note"] isKindOfClass:NSString.class]) {
    note.text = saved[@"note"];
  }
  __weak SKTextField *weak_note = note;
  [note addAction:[UIAction actionWithHandler:^(UIAction *action) {
          save_answer(identifier, nil, weak_note.text ?: @"");
        }]
      forControlEvents:UIControlEventEditingDidEnd];
  [stack addArrangedSubview:note];
  return stack;
}

static NSArray<SKEnumItem *> *yes_no(void)
{
  return @[ opt(@"yes", @"Yes"), opt(@"no", @"No"), opt(@"later", @"Ask me later") ];
}

static UIView *row_of(NSArray<UIView *> *views)
{
  UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:views];
  row.spacing = 10.0;
  row.alignment = UIStackViewAlignmentCenter;
  row.distribution = UIStackViewDistributionFill;
  [row addArrangedSubview:[[UIView alloc] init]]; /* Flexible end. */
  return row;
}

UIView *SKGalleryBuildQuestions(UIViewController *host)
{
  UIStackView *page = [[UIStackView alloc] init];
  page.axis = UILayoutConstraintAxisVertical;
  page.spacing = 14.0;

  [page addArrangedSubview:text(@"Open questions for Classic Touch. Try each one here, then pick "
                                @"an answer; it is saved at once. Already decided: the prototype "
                                @"layout with the dock and the drawer (N4, N6), Touch density, the "
                                @"four gestures, SHARiT's own panels only.",
                                SKLabelStyleSecondary)];

  /* N2: undo and redo buttons. */
  {
    SKButton *undo = [SKButton buttonWithTitle:nil icon:@"LOOP_BACK" style:SKButtonStyleGlass];
    undo.accessibilityLabel = @"Undo";
    SKButton *redo = [SKButton buttonWithTitle:nil icon:@"LOOP_FORWARDS" style:SKButtonStyleGlass];
    redo.accessibilityLabel = @"Redo";
    [page addArrangedSubview:card(@"N2",
                                  @"N2",
                                  @"Undo and redo buttons on screen?",
                                  @"Two glass buttons under the tool column, as in Blender's "
                                  @"prototype. The two- and three-finger taps (G3) work as well.",
                                  @"yes",
                                  yes_no(),
                                  row_of(@[ undo, redo ]))];
  }
  /* N3: file actions in the top row. */
  {
    NSMutableArray *buttons = [NSMutableArray array];
    for (NSArray *b in @[ @[ @"FILE_NEW", @"New" ], @[ @"FILE_FOLDER", @"Open" ],
                          @[ @"FILE_TICK", @"Save" ], @[ @"EXPORT", @"Export" ] ])
    {
      SKButton *button = [SKButton buttonWithTitle:nil icon:b[0] style:SKButtonStyleGlass];
      button.accessibilityLabel = b[1];
      [buttons addObject:button];
    }
    [page addArrangedSubview:card(@"N3",
                                  @"N3",
                                  @"Common file actions as icons in the top row?",
                                  @"New, Open, Save and Export beside the S menu. Everything stays "
                                  @"in File too.",
                                  @"yes",
                                  yes_no(),
                                  row_of(buttons))];
  }
  /* N5: tappable status bar. */
  {
    SKButton *chip1 = [SKButton buttonWithTitle:@"X" icon:nil style:SKButtonStyleGlass];
    SKButton *chip2 = [SKButton buttonWithTitle:@"Y" icon:nil style:SKButtonStyleGlass];
    SKButton *chip3 = [SKButton buttonWithTitle:@"Confirm" icon:nil style:SKButtonStyleGlass];
    SKButton *chip4 = [SKButton buttonWithTitle:@"123" icon:nil style:SKButtonStyleGlass];
    [page addArrangedSubview:card(@"N5",
                                  @"N5",
                                  @"A tappable status bar while a tool runs?",
                                  @"The keys a running tool listens to (X, Y, Z, Confirm, Cancel, its "
                                  @"options) become buttons in the status bar; \"123\" types an "
                                  @"exact amount.",
                                  @"yes",
                                  yes_no(),
                                  row_of(@[ chip1, chip2, chip3, chip4 ]))];
  }
  /* N7: split divider. */
  [page addArrangedSubview:card(@"N7",
                                @"N7",
                                @"A divider to split the screen between two editors?",
                                @"Drag an editor's button from the dock to the left or right half "
                                @"to split; the divider snaps at a third, half and two thirds. "
                                @"Underneath it is Blender's own area split, so files stay the "
                                @"same.",
                                @"yes",
                                yes_no(),
                                nil)];
  /* N8: density setting. */
  [page addArrangedSubview:card(@"N8",
                                @"N8",
                                @"Keep Compact and Balanced as a setting?",
                                @"Touch (44 pt rows) is the default you picked. A setting in "
                                @"Preferences › Interface would keep the denser rows for Pencil "
                                @"and trackpad users. Try them with the switch at the top.",
                                @"yes",
                                yes_no(),
                                nil)];
  /* D4: colours and Themes. */
  {
    NSMutableArray *chips = [NSMutableArray array];
    for (NSArray *s in @[ @[ @"Keyed", @(SKPropertyStateKeyed) ],
                          @[ @"Animated", @(SKPropertyStateAnimated) ],
                          @[ @"Driven", @(SKPropertyStateDriven) ],
                          @[ @"Overridden", @(SKPropertyStateOverridden) ],
                          @[ @"Changed", @(SKPropertyStateChanged) ] ])
    {
      SKNumberField *f = [[SKNumberField alloc] init];
      f.label = s[0];
      f.value = 1.0;
      f.step = 1.0;
      f.propertyState = (SKPropertyState)[s[1] unsignedIntegerValue];
      f.accessibilityLabel = s[0];
      [f.widthAnchor constraintEqualToConstant:150.0].active = YES;
      [chips addObject:f];
    }
    [page addArrangedSubview:card(@"D4",
                                  @"D4",
                                  @"Which of Blender's colours stay, and what does Themes control?",
                                  @"Recommended: every colour that means something stays (axes, "
                                  @"selection, keyframe and driver states as shown, node and icon "
                                  @"categories, strip types); Blender's grey widget colours go. "
                                  @"Themes keeps every meaning colour and the editor backgrounds.",
                                  @"keep the meaning colours",
                                  @[ opt(@"meaning", @"Meaning colours stay"),
                                     opt(@"all", @"Keep all Blender colours"),
                                     opt(@"later", @"Ask me later") ],
                                  row_of(chips))];
  }
  /* D5: which pictures Blender keeps drawing. */
  [page addArrangedSubview:card(@"D5",
                                @"D5",
                                @"Which pictures does Blender keep drawing?",
                                @"The 3D view is decided. Recommended: also the Image/UV picture and "
                                @"the Sequencer preview, with native controls around them. The "
                                @"alternative redraws them natively too (more work, more upkeep).",
                                @"Blender keeps the three pictures",
                                @[ opt(@"three", @"3D + Image + Sequencer"),
                                   opt(@"3d_only", @"Only the 3D view"),
                                   opt(@"later", @"Ask me later") ],
                                nil)];
  /* Haptics during drags. */
  {
    SKNumberField *snap = [[SKNumberField alloc] init];
    snap.label = @"Try with Ctrl";
    snap.value = 0.0;
    snap.step = 10.0;
    snap.precision = 2;
    snap.softMin = -10;
    snap.softMax = 10;
    snap.hardMin = -10;
    snap.hardMax = 10;
    snap.accessibilityLabel = @"Snapping demo";
    [snap.widthAnchor constraintEqualToConstant:260.0].active = YES;
    [page addArrangedSubview:card(@"haptics_drag",
                                  @"Haptics",
                                  @"Snap and limit ticks during a drag, or only on release?",
                                  @"With an Apple Pencil Pro or a trackpad: drag this field with "
                                  @"Ctrl latched on the puck (or a keyboard) and feel a tick at each "
                                  @"snap, and one at the limit, at most one every 80 ms. A finger "
                                  @"feels nothing on any iPad.",
                                  @"during the drag",
                                  @[ opt(@"during", @"During the drag"),
                                     opt(@"release", @"Only on release"),
                                     opt(@"off", @"No ticks") ],
                                  row_of(@[ snap ]))];
  }
  /* D7: icons. */
  {
    NSMutableArray *icons = [NSMutableArray array];
    for (NSString *name in @[ @"MESH_CUBE", @"MODIFIER", @"MATERIAL", @"OUTLINER", @"VIEWZOOM" ]) {
      SKButton *b = [SKButton buttonWithTitle:nil icon:name style:SKButtonStyleBareIcon];
      b.accessibilityLabel = name;
      [icons addObject:b];
    }
    [page addArrangedSubview:card(@"D7",
                                  @"D7",
                                  @"Blender's icons, or SF Symbols?",
                                  @"Recommended: Blender's icons for every Blender thing (objects, "
                                  @"data, modifiers, tools, editors); SF Symbols only for system "
                                  @"glyphs (chevrons, check marks, close, search). Today the app "
                                  @"swaps about 169 Blender icons for SF Symbols.",
                                  @"Blender's icons",
                                  @[ opt(@"blender", @"Blender's icons"),
                                     opt(@"symbols", @"Keep today's SF Symbols"),
                                     opt(@"later", @"Ask me later") ],
                                  row_of(icons))];
  }
  /* Edge swipes. */
  [page addArrangedSubview:card(@"edge_swipes",
                                @"Gestures",
                                @"Edge swipes to bring hidden parts back?",
                                @"Swipe up from the bottom edge for the asset shelf, down from the "
                                @"top for the header, in from the right for the dock, as on "
                                @"Blender's own iOS branch. They compete with the system's own edge "
                                @"gestures, so they start a little inside the edge.",
                                @"yes",
                                yes_no(),
                                nil)];
  /* Gate 2: add-on panels. */
  [page addArrangedSubview:card(@"addon_descriptions",
                                @"Gate 2",
                                @"May an add-on ship its own SHARiT panel description?",
                                @"With SHARiT's own panels only, add-on panels don't appear. An "
                                @"add-on could include a small description file (the same format "
                                @"SHARiT's panels use) so its author can give it panels in "
                                @"Classic Touch. Until then, Classic Desktop shows add-on panels.",
                                @"yes",
                                yes_no(),
                                nil)];

  SKLabel *where = text([NSString stringWithFormat:@"Answers are saved to %@.",
                                                   SKGalleryAnswersPath().lastPathComponent],
                        SKLabelStyleSmall);
  [page addArrangedSubview:where];
  return page;
}
