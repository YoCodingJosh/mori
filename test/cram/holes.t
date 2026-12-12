A `todo` compiles anywhere. `mori check` reports the type it needs, the values in scope
that fit, and expressions one step away that fill it (design.md "Holes", D0069). A hole is
no error, so the check passes.

  $ mkdir src
  $ cat > src/billing.mori <<'MORI'
  > fn invoice_total(items: List[LineItem], tax: TaxTable) -> Money {
  >   let subtotal = items.map { it.price * it.qty } |> Money.sum
  >   subtotal + todo
  > }
  > 
  > type Money = { cents: Int }
  > type LineItem = { price: Money, qty: Int }
  > 
  > /// A tax rate in percent.
  > type TaxTable = { rate: Int }
  > 
  > impl Add for Money {
  >   fn plus(self, other: Money) -> Money {
  >     Money { cents: self.cents + other.cents }
  >   }
  > }
  > 
  > impl Multiply[Int] for Money {
  >   fn times(self, factor: Int) -> Money {
  >     Money { cents: self.cents * factor }
  >   }
  > }
  > 
  > fn Money.zero() -> Money {
  >   Money { cents: 0 }
  > }
  > 
  > fn Money.sum(amounts: List[Money]) -> Money {
  >   amounts.fold(Money.zero()) { total, amount -> total + amount }
  > }
  > 
  > fn TaxTable.apply(self, to amount: Money) -> Money {
  >   Money { cents: amount.cents * self.rate / 100 }
  > }
  > MORI
  $ mori check src/billing.mori
  hole[H0001]: `todo` needs a value of type `Money`
   --> src/billing.mori:3:14
    |
  3 |   subtotal + todo
    |              ^^^^ expected Money
    = in scope: subtotal: Money, tax: TaxTable
    = candidates: tax.apply(to: subtotal), Money.zero()
  

A hole whose type nothing fixes says so, and offers nothing.

  $ cat > open.mori <<'MORI'
  > fn later() {
  >   let x = todo
  > }
  > MORI
  $ mori check open.mori
  hole[H0001]: `todo` stands for a value whose type nothing here fixes yet
   --> open.mori:2:11
    |
  2 |   let x = todo
    |           ^^^^ any type fits here so far
  
