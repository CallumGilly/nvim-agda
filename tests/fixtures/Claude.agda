module Claude where

data ℕ : Set where
  zero : ℕ
  suc  : ℕ → ℕ

data _≡_ {A : Set} (x : A) : A → Set where
  refl : x ≡ x

infixl 6 _+_
infix 4 _≡_

_+_ : ℕ → ℕ → ℕ
zero  + n = n
suc m + n = suc (m + n)

cong : {A B : Set} (f : A → B) {x y : A} → x ≡ y → f x ≡ f y
cong f refl = refl

+-zero : ∀ n → n + zero ≡ n
+-zero zero    = refl
+-zero (suc n) = cong suc (+-zero n)

test : ∀ n → suc (n + zero) ≡ suc n
test n = ?
