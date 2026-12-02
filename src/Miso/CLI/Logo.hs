-- | The miso logo: a bowl of ramen (🍜), in ASCII, shown by miso, miso
-- help (-h, --help) and miso --version when the output is a terminal.
module Miso.CLI.Logo (printLogo) where

import Control.Monad (when)
import Data.List (groupBy)
import Data.Function (on)

import Miso.CLI.Color

-- | Print the logo, if stdout is a terminal (so $(miso --version) is one line).
printLogo :: IO ()
printLogo = do
  tty <- isTerminal
  when tty $ do
    ls <- mapM line (zip art paint)
    putStrLn (unlines ls)
  where
    line (a, p) = concat <$> mapM run (groupBy ((==) `on` snd) (zip a (p ++ repeat ' ')))
    run cs = colored 1 (colors (snd (head cs))) (map fst cs)
    colors k =
      case k of
        's' -> [Dim]            -- steam
        'c' -> [Bold]           -- chopsticks
        'n' -> [Yellow]         -- noodles
        't' -> [Magenta]        -- naruto and egg
        'b' -> [Red]            -- the bowl
        _   -> []

-- The art, generated, with paint: the color of each character
-- (s steam, c chopsticks, n noodles, t toppings, b bowl).
art :: [String]
art =
  [ "                                                          /  /"
  , "                  (         (         (                 /  /"
  , "                   )         )         )              /  /"
  , "                  (         (         (             /  /"
  , "                   )         )         )          /  /"
  , "                  (         (         (         /  /"
  , "                   )         )         )      /  /"
  , "                  (         (         (     /  /"
  , "                                          /  /"
  , "          _..--'''''''''''''''''''''''''/''/'''''''''''--.._"
  , "      .-'' ~~~~  ~~~~~  ~~~~~~  ~~~~~ /~~/~~  ~~~~~  ~~~~ ''-."
  , "    .' ~~~~  ~~~~  .-\"\"-.  ~~~~~  ~~~  .--.  ~~~~~  ~~~~  ~~~ '."
  , "   (  ~~~~~  ~~~  ( @  )  ~~~  ~~~~  ( () )  ~~~~  ~~~~~~  ~~   )"
  , "   |'-..~~~~~~  '-..-'  ~~~~~~~~~~~  '--'  ~~~~~~  ~~~~~~ __..-'|"
  , "   |      ''''-----..............................-----''''      |"
  , "    \\                                                          /"
  , "     \\                                                        /"
  , "      '.                                                    .'"
  , "        '.                                                .'"
  , "          '-._                                        _.-'"
  , "              '-..__                            __..-'"
  , "                    ''---..................---''"
  , "                      |______________________|"
  ]

paint :: [String]
paint =
  [ "                                                          c  c"
  , "                  s         s         s                 c  c"
  , "                   s         s         s              c  c"
  , "                  s         s         s             c  c"
  , "                   s         s         s          c  c"
  , "                  s         s         s         c  c"
  , "                   s         s         s      c  c"
  , "                  s         s         s     c  c"
  , "                                          c  c"
  , "          bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbcbbcbbbbbbbbbbbbbbbb"
  , "      bbbb nnnn  nnnnn  nnnnnn  nnnnn cnncnn  nnnnn  nnnn bbbb"
  , "    bb nnnn  nnnn  tttttt  nnnnn  nnn  tttt  nnnnn  nnnn  nnn bb"
  , "   b  nnnnn  nnn  t t  t  nnn  nnnn  t tt t  nnnn  nnnnnn  nn   b"
  , "   bbbbbnnnnnn  tttttt  nnnnnnnnnnn  tttt  nnnnnn  nnnnnn bbbbbbb"
  , "   b      bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb      b"
  , "    b                                                          b"
  , "     b                                                        b"
  , "      bb                                                    bb"
  , "        bb                                                bb"
  , "          bbbb                                        bbbb"
  , "              bbbbbb                            bbbbbb"
  , "                    bbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  , "                      bbbbbbbbbbbbbbbbbbbbbbbb"
  ]
