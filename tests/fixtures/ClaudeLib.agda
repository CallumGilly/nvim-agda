module ClaudeLib where

open import Data.Nat using (ℕ; zero; suc; _+_)
open import Relation.Binary.PropositionalEquality using (_≡_; refl; cong)

-- Needs `sym`, which this import does not bring into scope.
symm : ∀ {m n : ℕ} → m ≡ n → n ≡ m
symm p = ?

-- Needs a module that is not imported.
comm : ∀ m n → m + n ≡ n + m
comm m n = ?

step : ∀ m n → suc (m + n) ≡ suc (n + m)
step m n = ?
