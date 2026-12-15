Actors (D0041) run on one scheduler, which gives each its turn. An actor is lowered to Core
as its state's initializer and one function per handler, named by its message. Each takes
the state, then the header's values, then the message's, and gives back the state beside
its result, as a `var self` method does (D0029). A field is the state's field, and a
private function is called with the state and the header, so the state it changes comes
back with its result.

  $ cat > counter.mori <<'MORI'
  > actor Counter(step: Int) {
  >   state count: Int = 0
  > 
  >   on bump() -> Int {
  >     add()
  >     count
  >   }
  > 
  >   fn add() {
  >     count += step
  >   }
  > }
  > 
  > let counter = spawn Counter(step: 2)
  > send counter.bump()
  > print("#{counter.bump()}")
  > MORI
  $ mori dump core counter.mori
  (def @Counter.add
    (fn
      ((state/8 State) (step/9 Int))
      (var
        (self/10 State)
        state/8
        (seq
          (let
            (holder/11 _)
            self/10
            (set self/10 (with.count holder/11 (%+ (.count holder/11) step/9))))
          (tuple self/10 ())))))
  (actor @Counter
    (init (fn ((step/6 Int)) (var (count/7 Int) 0 (record State count/7))))
    (on bump()
      (fn
        ((state/1 State) (step/2 Int))
        (var
          (self/3 State)
          state/1
          (seq
            (let
              (changed/4 _)
              (@Counter.add self/3 step/2)
              (seq (set self/3 (.0 changed/4)) (.1 changed/4)))
            (let (result/5 _) (.count self/3) (tuple self/3 result/5)))))))
  (main
    (let
      (counter/0 Ref[Counter])
      (spawn @Counter 2)
      (seq (cast counter/0 bump()) (%script.print(_:) (%Int.show (call counter/0 bump()))))))

An actor is lowered even when a protocol's default method is waiting to be lowered too.

  $ cat > defaults.mori <<'MORI'
  > protocol Named {
  >   fn name(self) -> String
  >   fn greeting(self) -> String {
  >     "hello, #{self.name()}"
  >   }
  > }
  > 
  > type Cat = { called: String }
  > 
  > impl Named for Cat {
  >   fn name(self) -> String {
  >     self.called
  >   }
  > }
  > 
  > actor Greeter {
  >   on greet(_ cat: Cat) -> String {
  >     cat.greeting()
  >   }
  > }
  > 
  > print(Cat { called: "Ash" }.greeting())
  > let greeter = spawn Greeter()
  > print(greeter.greet(Cat { called: "Moss" }))
  > MORI
  $ mori dump core defaults.mori | grep '^(actor'
  (actor @Greeter
