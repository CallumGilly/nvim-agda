module ClaudeStdlib where

open import Data.Nat using (ℕ; suc; _+_)
open import Data.List using (List; map; _++_)
open import Relation.Binary.PropositionalEquality using (_≡_)

-- Needs `sym` and `cong` of Relation.Binary.PropositionalEquality.
symm : ∀ {A : Set} {x y : A} → x ≡ y → y ≡ x
symm p = ?

congs : ∀ m n → m ≡ n → suc m ≡ suc n
congs m n p = ?

map-app : ∀ {A B : Set} (f : A → B) (xs ys : List A) → map f (xs ++ ys) ≡ map f xs ++ map f ys
map-app f xs ys = ?

-- Needs a module that is not imported.
comm : ∀ m n → m + n ≡ n + m
comm m n = ?
