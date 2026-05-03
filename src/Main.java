import java.util.*;
import parcs.*;

public class Main {
    public static void main(String[] args) throws Exception {
        task curtask = new task();
        curtask.addJarFile("WordCountParcs.jar");
        try {
            runParcs(curtask);
        } finally {
            curtask.end();
        }
    }

    private static void runParcs(task curtask) {
        try {
            String input = System.getProperty("input", "input.txt");
            String output = System.getProperty("output", "out/parcs_result.txt");
            int workers = Integer.parseInt(System.getProperty("workers", "2"));
            if (workers < 1) workers = 1;

            long start = System.currentTimeMillis();
            String text = WordCountUtil.readFile(input);
            ArrayList<String> chunks = WordCountUtil.splitByWords(text, workers);

            AMInfo info = new AMInfo(curtask, null);
            point[] points = new point[workers];
            channel[] channels = new channel[workers];

            for (int i = 0; i < workers; i++) {
                points[i] = info.createPoint();
                channels[i] = points[i].createChannel();
                points[i].execute("WordCountWorker");
                channels[i].write(chunks.get(i));
            }

            ArrayList<HashMap<String, Integer>> mapped = new ArrayList<HashMap<String, Integer>>();
            for (int i = 0; i < workers; i++) {
                @SuppressWarnings("unchecked")
                HashMap<String, Integer> part = (HashMap<String, Integer>) channels[i].readObject();
                mapped.add(part);
            }

            HashMap<String, Integer> total = WordCountUtil.merge(mapped);
            WordCountUtil.writeOutput(total, output);
            long end = System.currentTimeMillis();

            System.out.println("PARCS word count finished");
            System.out.println("Input file: " + input);
            System.out.println("Output file: " + output);
            System.out.println("Workers: " + workers);
            System.out.println("Unique words: " + total.size());
            System.out.println("Execution time ms: " + (end - start));
        } catch (Exception e) {
            e.printStackTrace();
            throw new RuntimeException(e);
        }
    }
}
