-- | A QR code of a URL, drawn in the terminal for a phone's camera: miso dev
-- shows the bundle of a Lynx program this way, for Lynx Explorer to scan.
--
-- Only what a URL needs of ISO/IEC 18004: bytes, error correction level L,
-- versions 1 to 6 (up to 134 bytes), and mask 0 (any mask is read; the
-- standard picks the one that looks best).
module Miso.CLI.QR (qrCode) where

import Data.Bits (shiftL, shiftR, testBit, xor, (.&.))
import Data.Char (ord)
import Data.List (sort, transpose)

-- | The lines of the code, with its quiet zone: two rows of modules to a
-- line, in half blocks.  A block is a dark module, or with light, a light
-- one (for a terminal that is dark, without colors).  Nothing for more than
-- 134 bytes, or a character that is not one byte.
qrCode :: Bool -> String -> Maybe [String]
qrCode light s
  | any (> 255) bytes = Nothing
  | otherwise = case [ v | v@(_, total, _, _) <- versions, length bytes <= total - 2 ] of
      [] -> Nothing
      v : _ -> Just (draw light (modules v bytes))
  where bytes = map ord s

-- | A version at level L: its number, its data codewords, and the error
-- correction codewords of each of its blocks, which are of one size.
versions :: [(Int, Int, Int, Int)]
versions = [ (1, 19, 7, 1), (2, 34, 10, 1), (3, 55, 15, 1), (4, 80, 20, 1), (5, 108, 26, 1), (6, 136, 18, 2) ]

-- | The modules (dark is True), row by row.
modules :: (Int, Int, Int, Int) -> [Int] -> [[Bool]]
modules (version, total, ec, blocks) bytes = rows (go cells (sort placed))
  where
    size = 17 + 4 * version
    cells = [ (y, x) | y <- [0 .. size - 1], x <- [0 .. size - 1] ]
    -- the data's modules, in the order the bits go in them: two columns at
    -- a time from the right, up then down, past the column of the timing
    path = [ (y, x) | right <- [ if r <= 6 then r - 1 else r | r <- [size - 1, size - 3 .. 1] ]
                    , vert <- [0 .. size - 1], j <- [0, 1]
                    , let x = right - j
                    , let y = if (right + 1) .&. 2 == 0 then size - 1 - vert else vert
                    , function size y x == Nothing ]
    -- masked (mask 0); the bits that are left over are 0
    placed = [ ((y, x), b /= even (y + x)) | ((y, x), b) <- zip path (bits ++ repeat False) ]
    bits = [ testBit c i | c <- codewords total ec blocks bytes, i <- [7, 6 .. 0] ]
    go [] _ = []
    go (c@(y, x) : cs) ps = case function size y x of
      Just b -> b : go cs ps
      Nothing -> case ps of
        (c', b) : ps' | c' == c -> b : go cs ps'
        _ -> False : go cs ps
    rows [] = []
    rows xs = take size xs : rows (drop size xs)

-- | A module that is not data: of a finder (with its separator), the
-- timing, the alignment pattern (one, in versions 2 to 6), or the format.
function :: Int -> Int -> Int -> Maybe Bool
function size y x
  | d <- minimum [ dist (y, x) c | c <- [(3, 3), (3, size - 4), (size - 4, 3)] ], d <= 4 = Just (d /= 4 && d /= 2)
  | size > 21, d <- dist (y, x) (size - 7, size - 7), d <= 2 = Just (d /= 1)
  | y == 6 = Just (even x)
  | x == 6 = Just (even y)
  | x == 8 && y == size - 8 = Just True
  | x == 8 && y <= 5 = fmt y
  | x == 8 && y == 7 = fmt 6
  | x == 8 && y == 8 = fmt 7
  | x == 7 && y == 8 = fmt 8
  | y == 8 && x <= 5 = fmt (14 - x)
  | y == 8 && x >= size - 8 = fmt (size - 1 - x)
  | x == 8 && y >= size - 7 = fmt (y - size + 15)
  | otherwise = Nothing
  where
    dist (a, b) (c, e) = max (abs (a - c)) (abs (b - e))
    -- the format: level L and mask 0, with its error correction, masked
    fmt i = Just (testBit (0x77C4 :: Int) i)

-- | The codewords: the data (its mode, its length, the bytes, and padding)
-- in blocks, then the error correction codewords of each block, both
-- interleaved.
codewords :: Int -> Int -> Int -> [Int] -> [Int]
codewords total ec blocks bytes = concat (transpose datas) ++ concat (transpose (map (remainder (generator ec)) datas))
  where
    n = length bytes
    -- 0100 (bytes), the length in 8 bits, the bytes, and 0000: the bytes
    -- are half a codeword off
    packed = (0x40 + n `shiftR` 4)
           : zipWith (\a b -> (a .&. 15) `shiftL` 4 + b `shiftR` 4) (n : bytes) (bytes ++ [0])
    padded = take total (packed ++ cycle [0xEC, 0x11])
    datas = chunks (total `div` blocks) padded
    chunks _ [] = []
    chunks k xs = take k xs : chunks k (drop k xs)

-- Reed-Solomon codes, over GF(256) with x^8 + x^4 + x^3 + x^2 + 1.

mul :: Int -> Int -> Int
mul a b = go a b 0
  where
    go _ 0 r = r
    go x y r = go (let x2 = x `shiftL` 1 in if x2 > 255 then x2 `xor` 0x11D else x2) (y `shiftR` 1) (if odd y then r `xor` x else r)

-- | The polynomial with the roots 2^0 .. 2^(n-1), the highest power first.
generator :: Int -> [Int]
generator n = foldl (\g a -> zipWith xor (g ++ [0]) (0 : map (mul a) g)) [1] (take n (iterate (mul 2) 1))

-- | The remainder of the message, times x^n, divided by the generator.
remainder :: [Int] -> [Int] -> [Int]
remainder gen msg = go (msg ++ replicate n 0)
  where
    n = length gen - 1
    go xs | length xs <= n = xs
    go (x : xs) = go (zipWith xor (map (mul x) (tail gen) ++ repeat 0) xs)
    go [] = []

-- | Two rows to a line, inside a quiet zone of four modules.
draw :: Bool -> [[Bool]] -> [String]
draw light ms = pairs (map (map (/= light)) (blank ++ map (\r -> quiet ++ r ++ quiet) ms ++ blank))
  where
    quiet = replicate 4 False
    blank = replicate 4 (replicate (length ms + 8) False)
    pairs (a : b : rest) = zipWith half a b : pairs rest
    pairs [a] = [zipWith half a (map (const light) a)]
    pairs [] = []
    half True True = '\x2588'
    half True False = '\x2580'
    half False True = '\x2584'
    half False False = ' '
