r := callcc(block(k, list(1,2,3) foreach(i, if(i == 2, k invoke(i))); 0)); r println
c := nil; n := 0; v := callcc(block(k, c = k; 1)); n = n + 1; if(n < 3, c invoke(n))
